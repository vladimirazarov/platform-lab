# Drills

A drill is a planned failure with a written hypothesis, run against the real lab, with the
evidence kept here. A number appears in the README only after a drill on this page produced it.

| # | Drill | Proves | Command | Status |
|---|---|---|---|---|
| 1 | [Bad release](01-bad-release.md) | A failing version is withdrawn automatically; the SLO holds | `make drill-bad-release` | run 2026-12-19: attempt 1 refuted (paused), fixed, attempt 2 confirmed |
| 2 | [Node loss under load](02-node-loss.md) | The service survives losing a worker; budget impact is measured | `make drill-node-loss` | run 2026-12-19: 2.05 % client failures in a 48 s blackhole, 0 in the SLI; back in 79 s |
| 3 | [Full rebuild](03-full-rebuild.md) | Everything comes back from Git and a backup; RTO and data loss measured | `make drill-rebuild` | run 2026-12-19: RTO 15 min 46 s, data loss 12 min; `make up` 15 min 35 s (over budget) |
| 4 | [Breaking schema change](04-schema-change.md) | A column rename never breaks the running version, and the middle release rolls back safely | guided (three PRs) | run 2026-12-19: 0 failed requests in production across 3 releases and a rollback; staging caught a skipped migration |
| 5 | [Burn-rate alert](05-burn-rate-alert.md) | The fast-burn page fires, reaches Alertmanager and has a runbook | `make drill-burn-rate` | not run yet |

## Page format

Every drill page has the same sections:

1. **Hypothesis**: what should happen, with numbers, written before the run.
2. **Setup**: the state the lab must be in.
3. **Commands**: exactly what was run.
4. **Evidence**: the generated `evidence/<time>-<drill>/summary.md`, Grafana screenshots of the
   dashboard *orders-api: SLO and releases* for the drill window, and the raw files.
5. **Result**: hypothesis confirmed or not, with the measured values.
6. **What changed afterwards**: commits made because of what the drill showed (or "nothing",
   with why).

Drills that cause user-visible impact (1, 2) also get a [postmortem](../postmortems/).

## Evidence

Scripts write to `docs/drills/evidence/<UTC time>-<drill>/`: `run.log` (every step with
timestamps), `summary.md` (the table copied into the drill page) and raw objects (AnalysisRuns,
k6 summary JSON, Alertmanager alerts). Commit the directory together with the filled-in page.
Timings also go to `.lab/timings.log` (local only).

## Before any drill

```bash
make status          # all applications Synced/Healthy, both rollouts Healthy
make ca              # scripts verify TLS against the lab CA
```

Let the lab run for at least 1 hour first: the 1 h burn-rate window and the dashboard need
history, and the backup CronJob needs to have run.
