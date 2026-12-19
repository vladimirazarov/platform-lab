# Runbook: OrdersApiErrorBudgetSlowBurn

| | |
|---|---|
| Severity | **ticket**: look at it today, not tonight |
| Meaning | orders-api in `{{ namespace }}` is spending its error budget faster than it accrues: 10 % of the budget in 1 day (burn rate > 3) or in 3 days (> 1). Nothing is on fire; the SLO will be broken within the month if nothing changes. |
| Signal | `orders:sli_errors:ratio_rate{2h,1d}` or `{6h,3d}` above the thresholds for 15 minutes |
| Dashboard | Grafana → *orders-api: SLO and releases* → *Error ratio*, last 7 days |

`export KUBECONFIG=$PWD/.lab/kubeconfig; NS=<namespace from the alert>`

## 1. Find the shape of the errors

A slow burn is usually a small, steady error source rather than an outage:

```bash
curl -s --cacert .lab/ca.crt --get https://prometheus.localhost/api/v1/query \
  --data-urlencode "query=sum by (handler, code) (increase(http_requests_total{job=\"orders-api\",namespace=\"$NS\",code=~\"5..\"}[1d]))"
```

| Pattern | Likely cause |
|---|---|
| One handler, steady | a code path that fails for some inputs → look at ERROR logs for that route |
| Bursts at the same minute every 15 minutes | the backup holding locks, or pod restarts → correlate with `kube_cronjob_status_last_schedule_time` |
| Bursts at release times | releases that are canary-safe but drop connections (shutdown) → check terminations around rollouts |
| Errors from one pod | a bad node or a stuck pod → delete the pod, check the node |

## 2. Decide

- Fix the cause in a normal pull request, released through the normal pipeline.
- If the remaining budget for the month is below 25 % (`orders:error_budget_remaining:ratio30d`),
  stop feature releases to that environment until it recovers; only fixes ship.

## 3. Close

Link the fix in the ticket and record the budget remaining before and after.
