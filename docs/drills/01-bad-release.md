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

Run on 2026-12-19, lab about 50 minutes old (`make up` at 15:00 UTC), staging traffic about
7 requests/s from the synthetic generator only.

- **Attempt 1** (15:38, analysis as first written), stopped by hand:
  [evidence/20261219T153845Z-bad-release/](evidence/20261219T153845Z-bad-release/)
  (`analysisruns.yaml`, `requests-by-version.txt`, `alert-rollout-paused.json`, `slo-at-pause.txt`)
- **Attempt 2** (15:52, after the fix `fce3955`):
  [evidence/20261219T155213Z-bad-release/summary.md](evidence/20261219T155213Z-bad-release/summary.md)
  (`analysisruns.yaml`, `canary-requests.txt`, `alerts-and-slo.txt`, `run.log`)

## Result

**Attempt 1: hypothesis refuted.** The canary did not abort. The analysis measured a 2-minute
window from 30 s after the step began; the canary was younger than the window, so each of the
first three measurements saw 20 to 60 requests, below the 60-request minimum. Three
inconclusive measurements paused the rollout with the bad version at 10 %:

| Measure | Measured |
|---|---|
| Analysis result | Inconclusive ×3, rollout `Paused` at step 1 (15:40:38) |
| Bad version exposed | 12 min 15 s at about 9 % of staging traffic, until removed by hand |
| Failed requests | **248** of 488 answered by the bad version (51 %) |
| `OrdersApiRolloutPaused` (ticket) | fired 15:50:53, 10 min 15 s after the pause, receiver `ticket` |
| `OrdersApiErrorBudgetFastBurn` (page) | fired 15:47:32 for staging (see "Young lab" below) |
| Withdrawal | `git revert` pushed 15:51:4x; staging Healthy on the stable version 15:52:06 |
| Production | 0 errors |

**Attempt 2: hypothesis confirmed for the gate, two side effects differ.**

| Measure | Hypothesis | Measured |
|---|---|---|
| Automatic rollback time | ≤ 120 s | **120 s** (± 2.1 s at each end, sampling period) |
| Measurements | 2 breaches | 15:53:36 inconclusive (scrape lag), 15:54:06 **45.8 %**, 15:54:36 **48.1 %** → abort |
| Peak 5 m error ratio, staging | < 7.2 % | 5.2 % |
| Failed requests (server-side) | ≤ 60 | **31** of 64 answered by the bad version |
| Staging error budget, lab age 52 min | see 5. | remaining −613 % after both attempts (279 failures against a budget of 43 requests: 0.5 % of 8 697) |
| `OrdersApiRolloutAborted` fired | yes | **no**: the revert came 16 s after the abort, before `for: 1m` |
| `OrdersApiErrorBudgetFastBurn` fired | no | still active from attempt 1; not caused by attempt 2 |
| Staging Healthy after the revert push | | 16 s |
| Production affected | no | no: 0 errors |

**Why the first measurement of attempt 2 was still inconclusive:** Prometheus scrapes every
15 s and `rate()` needs two samples per series, so 60 s after the step began the 1-minute
window held fewer than 30 of the canary's requests. The gate decided on the second and third
measurements. Exposure could drop to about 90 s with a lower minimum, at the price of less
resolution; 120 s is within the hypothesis, so it stays.

**Young lab:** the fast-burn page fired on staging because its `6 h` window held only the 50
minutes since `make up`. Twelve minutes at 5 % errors are then 5 % over "6 hours". In a lab with
6 hours of history the same incident reads about 0.17 % and would not page. The alerts are
right about the data they have; the data is short. This is the "window since `make up`" limit in
the README, now with a measured example.

## What changed afterwards

- `fce3955` fix(chart): the first measurement waits one full window; window 1 minute, minimum
  30 requests (was 2 minutes from 30 s, minimum 60). ADR 0003 records the revision.
- `eedb761` revert(demo): the bad release of attempt 1 taken out through Git.
- The paused-canary ticket (`OrdersApiRolloutPaused`) is what surfaced attempt 1 without a person
  watching. It stays; [postmortem 0001](../postmortems/0001-canary-paused-instead-of-aborting.md)
  covers attempt 1.
