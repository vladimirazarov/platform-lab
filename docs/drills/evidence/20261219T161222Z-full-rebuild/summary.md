# Full rebuild: 2026-12-19T16:23:08Z

`make up` failed its own 15-minute deadline at 16:12:00 (staging still Progressing; all
applications were healthy 23 s later), so the drill script stopped after `make up`. The remaining steps (wait for healthy, restore, first
read) ran by hand with the same scripts: continue.log. Times below are wall clock from the
`make down` start, so the deadline miss is inside the RTO.

| Measure | Value |
|---|---|
| make down | 8 s |
| make up until all applications Synced/Healthy | 935 s |
| Stall: health check used the previous cluster's CA (bug, fixed) | 641 s |
| Restore of orders-20261219T154500Z.dump | 3 s |
| First read of restored data through the Gateway | 0 s after restore |
| **RTO as run** (includes the stall) | **1587 s** |
| **RTO without the stall** | **946 s** |
| Backup used, taken at (UTC) | 2026-12-19 15:45:00 |
| Orders before destroy | 320 (newest 2026-12-19T15:56:35Z) |
| Orders right after restore | 140 (newest 2026-12-19T15:44:35Z) |
| **Data loss (time)** | **720 s** of orders: newest before minus newest restored |
| RPO target | 15 min (backup interval) + dump duration |

Raw: run.log (drill script until the deadline), continue.log, restore.log
