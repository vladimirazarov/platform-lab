# Node loss under load: 2026-12-19T16:42:35Z

| Measure | Value |
|---|---|
| Load | 50 iterations/s for 10 min (k6, constant arrival rate) |
| Stopped node | platform-lab-worker3 at +180 s, started again at +484 s |
| Victim's pods left the Service endpoints after (blackhole window) | 48 s |
| Ready pods back to the pre-stop count (3) on surviving nodes after | 79 s |
| Client-side failure rate (k6: >= 500 or no response) | 0.02049385507339998 |
| Client-side failures in budget terms | 1269 failed = 0.095 % of a 30-day budget at 103 req/s |
| Server-side 5xx / requests during drill | 0 / 64719.49683107521 |
| Error budget remaining (server-side SLI, since `make up`) before -> after | 0.8563246579257691 -> 0.9823025632706858 |

The server-side SLI does not see requests the Gateway could not deliver; the client-side rows do.
Only a worker is stopped: the control-plane node (Gateway, database, Prometheus) is a single
point of failure by design of this lab (see README, Known limits).

Raw: run.log, k6-summary.json, pods-on-victim-before.txt, pods-after.txt
