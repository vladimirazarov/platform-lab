# Postmortem: a lost worker blackholes a third of production traffic for 48 seconds

| | |
|---|---|
| Date | 2026-12-19 |
| Environment | production (under k6 load) |
| Duration of impact | 16:35:34 to about 16:36:22 UTC, 48 s; slow requests until about 16:36:57 |
| Impact | 1 269 failed requests (2.05 % of the drill's 61 921; about a third of traffic during the window). 0.095 % of a 30-day error budget at 103 requests/s. Server-side SLI: 0 errors |
| Detection | none by alerting: the SLI-based alerts cannot see requests that never reach a pod. Known only from the client (k6) |
| Source drill | [Drill 2](../drills/02-node-loss.md) |

## Summary

A worker node holding one of three production pods disappeared without a drain. For 48 seconds
the cluster still believed the node and its pod were healthy, and the Gateway kept sending a
third of requests to an address that no longer answered; those requests failed or timed out.
The node controller then marked the node unreachable, its endpoints were removed, and a
replacement pod was serving 31 seconds later.

## Timeline (UTC)

| Time | Event | Source |
|---|---|---|
| 16:32:34 | k6 starts, 50 iterations/s (about 103 requests/s) against production | `run.log` |
| 16:35:34 | `docker stop platform-lab-worker3`: one production pod, kube-state-metrics, the Argo CD repo server and the Cilium operator gone | `run.log`, `pods-on-victim-before.txt` |
| 16:35:34 – 16:36:22 | requests routed to the dead pod fail; answered rate drops by about a third (graph 1) | k6, Prometheus |
| 16:35:4x | kube-state-metrics series stop (graph 2): pod and node state invisible | Prometheus |
| 16:36:22 | node marked unreachable; the victim's pod leaves the Service endpoints (48 s) | `run.log` |
| 16:36:57 | replacement pod Ready on a surviving worker; 3 Ready pods again (79 s) | `run.log` |
| 16:40:38 | worker3 started again | `run.log` |
| 16:42:35 | k6 ends: 1 269 failed requests, server-side 5xx: 0 | `k6-summary.json`, Prometheus |

## What went well

- Recovery needed no person: eviction after `tolerationSeconds: 30` (instead of the default
  300 s) and a replacement within 79 s of the loss.
- The data path the lab cares about held: the database, the Gateway and Prometheus are on the
  control-plane node, and the orders-api request metrics kept flowing.
- The drill measured the client side. Without k6 there would be no evidence that anything
  happened.

## What went wrong

- **48 s of blackhole.** Until the node controller gives up on a node, nothing in the cluster
  knows its pods are gone, and the Gateway keeps balancing to them.
- **The SLI cannot see this class of failure.** It counts what the service answers; a request
  to a dead pod is answered by no one. The error budget rose during the incident.
- **Observability shared the failure domain.** kube-state-metrics was scheduled on a worker,
  against the stated design (observability on the control-plane node). Its series went missing
  for minutes, which would also silence any alert built on them.

## Where we got lucky

- The victim held one of three pods. With the HPA scaled down and two pods on one node, the
  same loss would take half the capacity.
- The control-plane node was not the victim: it is a single point of failure by design here.

## Contributing factors

- The Gateway has no outlier detection or retry on connect failure, so it relies entirely on
  endpoint removal.
- The node-monitor grace period is the Kubernetes default.
- The kube-prometheus-stack values pin Prometheus, Alertmanager and Grafana to the control-plane
  node, but not kube-state-metrics.

## Action items

| Action | Type | Commit or issue |
|---|---|---|
| Schedule kube-state-metrics on the control-plane node with the rest of the observability | detect | fix(monitoring), 2026-12-19; to verify in the next run of drill 2 |
| Edge SLI from Envoy (requests the Gateway failed to deliver) next to the service SLI | detect | open |
| Envoy outlier detection or retry on connect failure for the orders-api routes | mitigate | open: Gateway API retry is experimental in this Cilium version |
| Shorter node-monitor grace period on the lab cluster, measured with this drill | mitigate | open |
