# Runbook: OrdersApiRolloutAborted

| | |
|---|---|
| Severity | **ticket** |
| Meaning | A canary of orders-api in `{{ exported_namespace }}` failed its analysis and was aborted. Users are back on the stable version (canary weight 0), so this is not an outage. But Git still describes the version that failed, and Argo CD shows the application `Degraded` until Git is fixed. |
| Signal | `rollout_info{name="orders-api", phase="Degraded"} == 1` (Argo Rollouts controller metrics) |

`export KUBECONFIG=$PWD/.lab/kubeconfig; NS=<exported_namespace from the alert>`

## 1. Confirm users are safe

```bash
kubectl -n $NS get httproute orders-api -o jsonpath='{range .spec.rules[0].backendRefs[*]}{.name}={.weight} {end}{"\n"}'
```

Expected: `orders-api-stable=100 orders-api-canary=0`. If the canary weight is not 0, abort
explicitly by reverting the commit (step 3) and page.

## 2. Why did the analysis fail?

```bash
kubectl -n $NS get analysisruns.argoproj.io --sort-by=.metadata.creationTimestamp | tail -3
kubectl -n $NS get analysisrun <newest> -o jsonpath='{range .status.metricResults[*]}{.name}: {.phase}{"\n"}{range .measurements[*]}  {.finishedAt} {.phase} value={.value}{"\n"}{end}{end}'
```

Values are the canary's error ratio per measurement (limit 0.01). Then look at what changed:

```bash
git log -3 --format='%h %ci %an %s' -- apps/orders-api/values-$NS.yaml
```

## 3. Make Git match reality

Revert the change that produced the failing version, so Git again describes what runs:

```bash
git revert <commit> && git push
```

- staging: the revert of the staging pin (or of the values change).
- production: `make rollback-production` reverts the newest promotion.

Argo CD syncs; the Rollout sees the stable template again and becomes `Healthy` without a new
canary. The alert resolves.

## 4. Fix forward

The failing version is a bug report with evidence: the AnalysisRun values and the canary pod
logs (`kubectl -n $NS logs -l rollouts-pod-template-hash=<canary hash>`, available for 30 s
after the abort, or in Grafana/Prometheus afterwards).

## Paused canary

`OrdersApiRolloutPaused`: the analysis had too few canary requests (fewer than
`canary.analysis.minRequests` in `canary.analysis.window`) more than `inconclusiveLimit` times,
so the rollout stopped half-way and waits for a person.

1. Is there traffic? `kubectl -n load get deploy synthetic-traffic` should show 1/1 Ready.
   Without traffic the gate has nothing to judge. Fix the traffic, then retry the analysis:
   `kubectl argo rollouts -n $NS retry rollout orders-api`.
2. With traffic present, read the AnalysisRun
   (`kubectl -n $NS get analysisrun -l rollouts-pod-template-hash --sort-by=.metadata.creationTimestamp`).
   If the canary got no requests while stable did, its pods are not in the route: check
   `kubectl -n $NS get httproute orders-api -o yaml` for the weights.
3. Do not `promote` a paused canary to make the alert go away. Promote only with evidence that
   the canary is good, or `abort` it and treat it as in step 3 above.
