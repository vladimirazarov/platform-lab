# Postmortem: canary paused instead of aborting, bad version served staging for 12 minutes

| | |
|---|---|
| Date | 2026-12-19 |
| Environment | staging |
| Duration of impact | 15:39:08 to 15:51:4x UTC, about 12 min 35 s |
| Impact | 248 failed requests (HTTP 500) of 488 answered by the bad version; about 9 % of staging traffic hit it. Staging error budget since `make up`: from 100 % to about −570 %. Production: none. |
| Detection | `OrdersApiErrorBudgetFastBurn` (page) at 15:47:32, 8 min 24 s after the first failure; `OrdersApiRolloutPaused` (ticket) at 15:50:53 |
| Source drill | [Drill 1, attempt 1](../drills/01-bad-release.md) |

## Summary

A release with a known fault (half of all requests answered 500) reached 10 % of staging traffic,
as designed. The canary analysis that should have aborted it within two minutes returned
"inconclusive" three times, so Argo Rollouts paused and waited for a person, with the bad version
still serving. It ended when the release was reverted in Git, 12 minutes later.

## Timeline (UTC)

| Time | Event | Source |
|---|---|---|
| 15:38:47 | Bad release pushed (`df3707a`, `FAULT_ERROR_RATE=0.5`) | `run.log` |
| 15:39:04 | Argo CD synced; Rollout starts new ReplicaSet `5666ff485d` | `run.log` |
| 15:39:08 | Canary weight 10 % on the HTTPRoute; first failed requests | `run.log`, Prometheus |
| 15:39:37 | Measurement 1: no result (canary requests in 2-minute window below 60) | `analysisruns.yaml` |
| 15:40:07 | Measurement 2: no result | `analysisruns.yaml` |
| 15:40:37 | Measurement 3: no result; `inconclusive (3) > inconclusiveLimit (2)` | `analysisruns.yaml` |
| 15:40:38 | Rollout `Paused` at step 1, canary still at 10 % | `run.log` |
| 15:47:32 | `OrdersApiErrorBudgetFastBurn` firing for staging, receiver `page` | Alertmanager |
| 15:50:53 | `OrdersApiRolloutPaused` firing, receiver `ticket` | `alert-rollout-paused.json` |
| 15:51:4x | Bad release reverted in Git (`eedb761`) and pushed | Git |
| 15:52:06 | Staging `Healthy` on the stable ReplicaSet `8557dd54c6`; impact over | `kubectl` poll |

## What went well

- **The blast radius held.** The canary never got more than its 10 % step, and production was
  untouched (0 errors). Staging and production being separate, with promotion only by tag,
  meant a broken gate cost staging only.
- **Two independent signals caught it without a person watching:** the SLO page (from the error
  ratio) and the paused-canary ticket (from the rollout state). Neither depends on the analysis
  that failed.
- **Withdrawal through Git took 20 seconds** from push to Healthy, and left Git describing what
  runs.

## What went wrong

- **The gate measured a window longer than the canary's life.** Every measurement asked for at
  least 60 canary requests in the last 2 minutes, starting 30 s after the step. At about
  0.7 requests/s, the canary had about 20, 40 and 60 requests at those moments. The minimum
  could not be met before the third measurement, which was the limit.
- **"Inconclusive" was treated as "wait".** That is the safe default against promoting blind,
  but here the data that did exist (51 % errors) would have justified an abort. A pause keeps
  the bad version serving.
- **The two numbers were chosen separately.** The window and minimum came from a resolution
  argument (one error must not abort); the initial delay came from the original 1-minute
  design. Nobody checked them against each other, and no test renders the timing.

## Where we got lucky

- It was staging, and synthetic traffic. With a real user base the 10 % would have been
  customers' checkouts for 12 minutes.
- The lab was young, so the fast-burn page fired at all. In a lab with 6 hours of history, 12
  minutes at 5 % errors reads about 0.17 % on the 6 h window, and only the paused-canary ticket
  would have surfaced it: a ticket, not a page, 10 minutes after the pause.

## Contributing factors

- Low traffic at 10 % weight: the gate's resolution and its speed pull in opposite directions,
  and the first design did not resolve the tension explicitly.
- `rate()` needs two scrapes per series (15 s interval), which delays the first usable sample of
  a new pod by up to 30 s beyond the window.
- No automated check that `initialDelay ≥ window` in the AnalysisTemplate.

## Action items

| Action | Type | Commit or issue |
|---|---|---|
| First measurement waits one full window; window 1 m, minimum 30 requests | prevent | `fce3955` |
| Re-run the drill with the fix: aborted after 120 s, 31 failed requests | verify | [drill 1, attempt 2](../drills/01-bad-release.md#result) |
| ADR 0003 records the revision and the resolution trade-off | document | `fce3955` |
| Count a measurement with a high error ratio as failed even below the minimum when the failures alone exceed what one stray error explains (e.g. ≥ 5 errors) | prevent | open: needs a second metric in the AnalysisTemplate |
| Page, not ticket, when a paused canary is serving a breaching error ratio | detect | open |
