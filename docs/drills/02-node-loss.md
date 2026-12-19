# Drill 2: Node loss under load

**Status: not run yet.**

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

*To fill:* `evidence/<time>-node-loss/summary.md`; dashboard panels *Request rate by status*,
*Pods by node*, *Error ratio*; the k6 summary (client-side failure rate, p95, p99).

## Result

*To fill.*

| Measure | Hypothesis | Measured |
|---|---|---|
| Client-side failure rate during the drill | < 5 % overall, concentrated in ≤ 60 s | |
| Server-side 5xx during the drill | ≈ 0 | |
| Minimum replicas Ready on surviving nodes after the stop | ≤ 120 s | |
| Production error budget spent | | |

## What changed afterwards

*To fill.* Likely candidates if the hypothesis holds: Envoy retries on connect failure
(HTTPRoute retry, Gateway API experimental), outlier detection, or a shorter
node-monitor grace period, each with its own trade-off.
