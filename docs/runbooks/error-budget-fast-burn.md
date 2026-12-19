# Runbook: OrdersApiErrorBudgetFastBurn

| | |
|---|---|
| Severity | **page**: act now |
| Meaning | orders-api in `{{ namespace }}` is failing requests fast enough to spend 2 % of the 30-day error budget in 1 hour (burn rate > 14.4), or 5 % in 6 hours (> 6). At this rate the whole budget is gone in under 5 days. |
| Signal | `orders:sli_errors:ratio_rate{5m,1h}` or `{30m,6h}` above the thresholds for 2 minutes ([definitions](../definitions.md#multi-window-burn-rate-alert)) |
| Dashboard | Grafana → *orders-api: SLO and releases*, namespace = the alert's namespace |

Set up a shell first: `export KUBECONFIG=$PWD/.lab/kubeconfig; NS=<namespace from the alert>`.

## 1. Is it still happening? (1 minute)

The alert has two branches. Check both short windows:

```bash
for w in 5m 30m; do
  curl -s --cacert .lab/ca.crt --get https://prometheus.localhost/api/v1/query \
    --data-urlencode "query=orders:sli_errors:ratio_rate$w{namespace=\"$NS\"}" | jq -r ".data.result[0].value[1] // \"none\" | \"$w: \(.)\""
done
```

- **5m above 0.072, or 30m above 0.03:** still burning at page rate. Continue at step 2.
- **Both below:** it stopped. Continue at step 4.
- **`none`:** the SLI is not being measured. See [sli-missing](sli-missing.md).

## 2. Did something change? (2 minutes)

Most incidents follow a change. Check in this order:

```bash
git log --since='3 hours ago' --format='%h %ci %s' -- apps/ platform/   # what Git changed
kubectl -n $NS get rollout orders-api -o jsonpath='{.status.phase} step={.status.currentStepIndex}{"\n"}'
kubectl -n argocd get applications.argoproj.io orders-api-$NS -o jsonpath='{.status.sync.revision} {.status.health.status}{"\n"}'
kubectl get ciliumnetworkpolicies -A -l drill   # a drill fault left behind?
```

- **A canary is in progress** → it will abort on its own if the canary is the cause. If errors
  come from the stable version too, abort it: revert the commit (step 3).
- **A release finished in the last hour** → roll back: `make rollback-production` (production)
  or `git revert <commit> && git push` (staging). Do not debug first; restore service first.

## 3. Where do the errors come from? (5 minutes)

```bash
# Which routes and codes
curl -s --cacert .lab/ca.crt --get https://prometheus.localhost/api/v1/query \
  --data-urlencode "query=sum by (handler, code) (rate(http_requests_total{job=\"orders-api\",namespace=\"$NS\",code=~\"5..\"}[5m]))"
# What the service says
kubectl -n $NS logs -l app.kubernetes.io/name=orders-api --since=10m | grep '"level":"ERROR"' | tail -20
# The database
kubectl -n $NS get pod orders-db-0 -o wide
kubectl -n $NS exec orders-db-0 -- pg_isready -h 127.0.0.1
```

| Finding | Action |
|---|---|
| Errors (503) on every route, logs show `database unavailable` / timeout to `orders-db` | Database: is `orders-db-0` Running and Ready? Events: `kubectl -n $NS describe pod orders-db-0`. Any `ingressDeny` CiliumNetworkPolicy in the namespace? Remove it if it is a drill leftover. |
| `injected fault` in responses | `FAULT_ERROR_RATE` is set in `apps/orders-api/values-$NS.yaml`; set it to `"0"` by commit. |
| Errors only on one route | Code path regression: roll back the last release. |
| Pods restarting (`kubectl -n $NS get pods`) | `kubectl -n $NS describe pod ...` for OOMKilled / probe failures. |

## 4. Afterwards

- Confirm `orders:sli_errors:ratio_rate5m` is back near 0 and the alert resolved in Alertmanager.
- Note the remaining budget: `orders:error_budget_remaining:ratio30d{namespace="$NS"}`.
- Write a postmortem in `docs/postmortems/` if production lost more than 2 % of its budget.
