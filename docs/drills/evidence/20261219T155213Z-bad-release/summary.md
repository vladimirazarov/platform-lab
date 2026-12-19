# Bad release: 2026-12-19T15:54:36Z

| Measure | Value |
|---|---|
| Bad commit | `cf875ef` (FAULT_ERROR_RATE=0.5) |
| Result | aborted |
| Automatic rollback time | 120 s (measured sampling period 2.1 s: precision ± 2.1 s at each end) |
| Staging error ratio, 5 m window, at abort | 0.04005340513807581 |
| Staging error budget remaining (since `make up`, max 30 d) | -6.1261664122722 |
| Production error ratio, 5 m window | 0 |

Raw: run.log, analysisruns.yaml, rollout.yaml
