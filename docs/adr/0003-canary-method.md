# ADR 0003: Canary with Argo Rollouts, Gateway API weights and Prometheus analysis

- Status: accepted
- Date: 2026-12-19

## Context

A release must not be able to take production down. "Cannot" means: a bad version reaches only a
small share of requests, for a bounded time, and is withdrawn without a human. The decision must
come from the same signal the SLO is defined on, so that the gate and the promise agree.

## Options

| Option | Traffic share | Automatic decision | Notes |
|---|---|---|---|
| Deployment rolling update | by pod count, not controlled | no (only readiness) | A pod that is Ready but returns 500s is rolled out everywhere |
| Argo Rollouts, canary by replica count | approximate (1 of 10 pods = 10 %) | yes | Share depends on replica count and HPA |
| Argo Rollouts, canary with traffic router | exact request weight | yes | Needs a traffic router (Gateway API plugin) |
| Flagger | exact | yes | Second controller model; Argo CD + Argo Rollouts share tooling |
| Blue/green | 0 % or 100 % | yes (pre/post analysis) | Every user moves at once; needs double capacity |

## Decision

Argo Rollouts canary with the Gateway API traffic-router plugin, which sets weights on the
HTTPRoute `orders-api`:

- Steps: **10 % → analysis → 50 % → analysis → 100 %**.
- Analysis per step: 4 measurements, 30 s apart, of the **canary pods' own** error ratio over
  1 minute (Prometheus, `rollouts_pod_template_hash` label), the first one minute after the step
  starts. More than one measurement above **1 %** aborts. A measurement over fewer than 30 canary
  requests is inconclusive; more than two
  inconclusive measurements pause the rollout for a person (ticket `OrdersApiRolloutPaused`).
  It never promotes blind. The numbers live in `canary.analysis` in the chart's values.yaml.
- Abort: weight back to 0 immediately; canary pods scaled down after 30 s.
- Argo CD ignores the HTTPRoute weights (`ignoreDifferences` + `RespectIgnoreDifferences`) so it
  does not fight the Rollouts controller.
- A synthetic traffic generator sends a constant load (5 iterations/s, about 7 requests/s,
  mostly reads) to each environment, so every step has data even when nobody uses the shop.
- The service turns a database that does not answer within 2 s into a 503, so a canary that
  hangs on the database is counted as failing, not as slow.

The 1 % threshold is twice the SLO's 0.5 %: strict enough that a version which would break the SLO
is stopped. Resolution sets the floor: at 10 % weight the canary gets about 0.7 requests/s, so
1 minute holds about 40 requests and one error is 2.5 %. One stray error therefore fails one
measurement, which `failureLimit: 1` tolerates; a real regression fails several. Below 60
requests a ratio means too little to act on, hence inconclusive.

Revised after drill 1: the first version measured a 2-minute window from 30 s after the step
started. The canary was younger than the window, every measurement saw fewer than the minimum,
and the rollout paused with the bad version still at 10 % instead of aborting. The first
measurement now waits one full window.

## Consequences

- A bad version is exposed to at most 10 % of requests until the second breached measurement:
  one window (60 s) before the first measurement + 30 s to the second, if errors start at once
  (about 90 s, plus the abort itself). Drill 1 measures it.
- The gate judges errors only. A version that is slow but answers is not stopped; nor is a
  regression that appears only at 100 %, since promotion follows the 50 % step.
- Releases take a few minutes per environment even when healthy; that is the price of evidence.
- A manual rollback (revert of the promotion commit) runs through the same steps. Fast rollback
  without analysis would be possible (`kubectl argo rollouts undo` or abort), but every change
  through Git keeps one path and one audit trail.
- Schema changes are not protected by the canary: both versions share one database. That is why
  migrations follow expand/contract (drill 4).
