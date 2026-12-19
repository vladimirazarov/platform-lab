# Drill 1: Bad release

**Status: not run yet.** Sections marked *to fill* are written after the run, from the evidence.

## Hypothesis

A release in which 50 % of business requests fail is shipped to staging through the normal Git
path. Then:

1. Argo CD syncs it; Argo Rollouts starts a canary at 10 % of requests.
2. The first analysis measurements see the canary's error ratio far above 1 % (expected ≈ 50 %).
   After the second breach the rollout aborts.
3. Canary weight returns to 0 within **≤ 120 s** of the first canary request
   (one 60 s window before the first measurement + 30 s to the second + controller reaction).
4. Users see at most 10 % × 50 % = **5 % failed requests**, for that time only.
5. Failed requests ≈ 10 req/s × 10 % × 50 % × ≤ 120 s ≈ **≤ 60**. Budget spent is
   failures / (0.005 × requests recorded so far): the 30-day window of a lab that is hours old
   holds only those hours, so the same 60 failures cost far more budget on a young lab
   (≈ 33 % after 1 hour of 10 req/s) than on a 30-day-old one (≈ 0.05 %). Record the lab's age
   with the result.
6. `OrdersApiRolloutAborted` (ticket) fires; `OrdersApiErrorBudgetFastBurn` does **not**: the
   5 m window may cross 7.2 % only if the abort is slow, and the 1 h window will not.
7. Production is not touched.

## Setup

- Lab healthy (`make status`), staging Rollout `Healthy`, synthetic traffic running.
- Working tree clean, on `main`, able to push.

## Commands

```bash
make drill-bad-release     # = scripts/demo.sh --bad-only --evidence
```

What the script does:

1. Sets `faultInjection.errorRate: "0.5"` and a new `platform-lab/release` annotation in
   `apps/orders-api/values-staging.yaml`, commits, pushes, asks Argo CD to refresh.
2. Polls the Rollout and the HTTPRoute every 2 s; logs each change of phase, step and weight.
3. On abort: records the automatic rollback time, saves AnalysisRuns and the Rollout.
4. Reverts the bad commit and pushes, so Git again describes what runs; waits for `Healthy`.

The fault is a real release: a new pod template revision, delivered by Git, Argo CD and Argo
Rollouts exactly like a code change. Only the source of the errors (a configuration value
instead of a bug) differs.

## Evidence

*To fill:* link `evidence/<time>-bad-release/summary.md`, and add screenshots of the dashboard
panels *Rollout: traffic share by ReplicaSet*, *Error ratio*, *Rollout phase* for the drill
window.

## Result

*To fill.*

| Measure | Hypothesis | Measured |
|---|---|---|
| Automatic rollback time | ≤ 120 s | |
| Peak 5 m error ratio, staging | < 7.2 % | |
| Failed requests (server-side) | ≤ 60 | |
| Staging error budget spent, and lab age | see 5. | |
| `OrdersApiRolloutAborted` fired | yes | |
| `OrdersApiErrorBudgetFastBurn` fired | no | |
| Production affected | no | |

## What changed afterwards

*To fill.*
