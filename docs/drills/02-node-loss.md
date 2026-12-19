# Drill 2: Node loss under load

**Status: run 2026-12-19. Recovery confirmed; the failures were invisible to the SLI, as predicted; observability was not as independent of the workers as assumed.**

## Hypothesis

During 10 minutes of k6 load against production (50 iterations/s ≈ 105 req/s), the worker running
the most orders-api pods is stopped with `docker stop` at minute 3: an abrupt loss, not a drain.

1. Until the node controller marks the node NotReady (`node-monitor-grace-period`; the drill
   measures the real value instead of assuming the default), the control plane does not know the
   node is gone. Envoy keeps sending a share of requests to the dead pods' endpoints. Those requests fail at
   the Gateway (connect timeout / 503) and **are not in the server-side SLI**: the k6
   client-side failure rate will be higher than the SLI error ratio. Expected client-side
   failures: up to **⅓ of requests for ≤ 60 s** (one of three replicas unreachable until its
   endpoints are removed).
2. When the node is marked unreachable, its endpoints are removed (pods turn NotReady); errors stop.
3. 30 s later (`tolerationSeconds: 30`, default would be 300 s) the pods are evicted and the
   Rollout's ReplicaSet creates replacements on the surviving workers. As many pods Ready on the
   surviving workers as were Ready in total before the stop (under this load the HPA runs more
   than the minimum of 3) within **≤ 120 s** of the stop.
4. Prometheus, Grafana, PostgreSQL, the Envoy ingress and the synthetic traffic are on the
   control-plane node and keep working (by placement, ADR 0004). The drill says nothing about
   database failover or the loss of the control plane. Cluster services that may sit on the
   victim (CoreDNS replicas, kube-state-metrics, the Argo Rollouts controller, the Cilium
   operator) are listed in `pods-on-victim-before.txt`; their loss is part of what is observed.
5. Error budget: the client-side failures, converted to a share of a 30-day budget at the drill's
   request rate, are the number that counts. The server-side SLI stays near zero by
   construction (see the SLI's known gap), and the summary says so next to it.

## Setup

- Lab healthy, production running at least 3 replicas spread over the 3 workers
  (`kubectl -n production get pods -o wide`).
- Docker has enough memory for k6 (≈ 300 MB).

## Commands

```bash
make drill-node-loss            # RATE=50 by default; RATE=100 make drill-node-loss for more
```

The script picks the victim node, starts k6 (Docker on the kind network), stops the node at
+180 s, records when the victim's pods leave the Service endpoints (the blackhole window) and
when the surviving nodes hold as many Ready pods as there were before the stop (polling every
2 s), starts the node again at +480 s and reports client-side failures in budget terms.

## Evidence

[evidence/20261219T163234Z-node-loss/summary.md](evidence/20261219T163234Z-node-loss/summary.md),
`k6-summary.json`, `pods-on-victim-before.txt`, `pods-after.txt`, `run.log`, and the graphs
below (Prometheus range queries, the same the dashboard uses; `scripts/plot-drill.py`). The
lab's CA is not trusted by the browser used for the run, so there are no Grafana screenshots.

![Drill 2 graphs](evidence/20261219T163234Z-node-loss/graphs.svg)

## Result

k6: 50 iterations/s, 103 requests/s, 10 minutes, 61 921 requests. `platform-lab-worker3` stopped
at 16:35:34 with 1 of the 3 production pods (and a staging pod, the Argo CD repo server, the
Cilium operator and kube-state-metrics).

| Measure | Hypothesis | Measured |
|---|---|---|
| Client-side failure rate during the drill | < 5 % overall, concentrated in ≤ 60 s | **2.05 %** (1 269 of 61 921): 0.095 % of a 30-day error budget at this rate |
| Blackhole: victim's pods out of the Service endpoints | ≤ 60 s | **48 s** |
| Server-side 5xx during the drill | ≈ 0 | **0** of 64 719: the failed requests never reached a pod |
| Pods Ready on surviving nodes back to 3 | ≤ 120 s | **79 s** |
| Production error budget (server-side SLI) | unchanged | 85.6 % → 98.2 %: rose, because 10 minutes of clean load diluted the young lab's earlier errors |
| p99 of `create` | | 2.07 s, max 5 s (k6 timeout): requests stuck on the dead pod's connections |

**Confirmed:** the failures are confined to the blackhole window: 1 269 is about a third of
103 requests/s over 48 s (≈ 1 650); the rest timed out or was answered before the connections broke. The
replacement pod was Ready 79 s after the stop: 48 s to notice the node, 30 s of
`tolerationSeconds`, about 1 s to start.

**The SLI did not see it,** exactly as written in the hypothesis: the server-side error budget
says nothing happened. A user saw 1 269 failures. That is the measured size of the SLI's known
gap, and it is why this drill reports the client-side number.

**Refuted: observability is independent of the workers.** kube-state-metrics ran on the victim.
From the stop until it was rescheduled, every pod- and node-level series it exports was missing:
the second graph has a 5-minute hole, and any alert built on `kube_*` series would have gone
silent exactly when it mattered. The orders-api request metrics (scraped from the pods by the
Prometheus on the control-plane node) kept flowing.

## What changed afterwards

- fix(monitoring): kube-state-metrics pinned to the control-plane node (not yet re-measured).
- [Postmortem 0002](../postmortems/0002-worker-loss-blackhole.md) with action items: shorten the
  blackhole (node-monitor grace period, Envoy outlier detection or retry on connect failure),
  schedule kube-state-metrics on the control-plane node with the rest of the observability, and
  an edge SLI from Envoy so that the budget sees what users see.
- `scripts/plot-drill.py`: drill graphs from Prometheus without a browser.
