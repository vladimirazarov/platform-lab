# Runbook: OrdersApiSliMissing

**Severity:** page. **Fires when:** Prometheus has no `http_requests_total{job="orders-api", namespace="production"}` sample for 10 minutes, held for 5 more.

**Why it pages:** every SLO alert reads this metric. While it is missing, `OrdersApiErrorBudgetFastBurn` cannot fire however bad production is. An unmeasured SLO counts as a broken one until proven otherwise.

## 1. Is production serving?

```bash
curl -sS --cacert .lab/ca.crt https://orders.localhost/orders?limit=1 -o /dev/null -w '%{http_code}\n'
kubectl -n production get rollout orders-api
kubectl -n production get pods -l app.kubernetes.io/name=orders-api
```

- **No pods, or none Ready:** this is an outage, not a monitoring problem. Go to [error-budget-fast-burn](error-budget-fast-burn.md) step 2.
- **Serving fine:** the measurement broke. Continue.

## 2. Is Prometheus scraping the pods?

Open https://prometheus.localhost/targets and filter for `podMonitor/production/orders-api`.

| What you see | Likely cause | Fix |
|---|---|---|
| No target at all | PodMonitor gone or its selector no longer matches the pod labels | `kubectl -n production get podmonitor orders-api -o yaml`; compare `selector` with the pod labels; fix in the chart |
| Target `down`, "context deadline exceeded" | NetworkPolicy blocks monitoring → pod:9090 | `kubectl -n production get networkpolicy allow-metrics-scrape -o yaml` |
| Target `up`, but no `http_requests_total` | Metric renamed or job label changed | `curl` the pod's `:9090/metrics`; compare with `job="orders-api"` in the rules |

## 3. Close

The alert resolves on its own once samples return. Write down how long the SLO went unmeasured, since the error budget for that time is unknown.
