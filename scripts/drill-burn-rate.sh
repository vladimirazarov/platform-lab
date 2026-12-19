#!/usr/bin/env bash
# Drill 5: error-budget burn. Cut staging's orders-api off its database for up to 15 minutes and
# check that OrdersApiErrorBudgetFastBurn fires (severity=page) and reaches Alertmanager.
#
# Fault: a CiliumNetworkPolicy with ingressDeny on the database (deny wins over every allow),
# then a restart of the database pod so no existing connection survives. This is the one
# out-of-band change in the lab: it is applied with kubectl, labelled drill=burn-rate, and removed
# by this script (also on Ctrl-C). Argo CD does not prune it because no Application owns it.
#
# Expected: the API answers 500 to every business request (readiness does not depend on the
# database, so the failures reach the SLI) -> 5m and 1h error ratios pass 7.2 % -> alert pending
# -> firing after `for: 2m`.
. "$(dirname "$0")/lib.sh"

NS=staging
ev="$(evidence_dir burn-rate)"
exec > >(tee "$ev/run.log") 2>&1
ensure_ca

cleanup() {
  kubectl -n $NS delete ciliumnetworkpolicy drill-deny-db --ignore-not-found >/dev/null
  log "fault removed"
}
trap cleanup EXIT

t0=$(epoch)
kubectl apply -f - <<EOF
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: drill-deny-db
  namespace: $NS
  labels: { drill: burn-rate }
spec:
  endpointSelector:
    matchLabels: { app.kubernetes.io/name: orders-db }
  ingressDeny:
    - fromEntities: [all]
      toPorts:
        - ports: [{ port: "5432", protocol: TCP }]
EOF
kubectl -n $NS delete pod orders-db-0 --wait=false >/dev/null
log "fault injected: staging database unreachable"

fired="" state=""
while [ $(( $(epoch) - t0 )) -lt 900 ]; do
  state="$(curl -s --cacert "$CA" --get https://alertmanager.localhost/api/v2/alerts \
    --data-urlencode 'filter=alertname="OrdersApiErrorBudgetFastBurn"' --data-urlencode 'filter=namespace="staging"' |
    python3 -c 'import json,sys; a=json.load(sys.stdin); print(a[0]["status"]["state"] if a else "none")')"
  ratio="$(prom 'orders:sli_errors:ratio_rate5m{namespace="staging"}')"
  log "error ratio 5m=$ratio  alertmanager=$state"
  if [ "$state" = active ]; then fired=$(( $(epoch) - t0 )); break; fi
  sleep 15
done

curl -s --cacert "$CA" --get https://alertmanager.localhost/api/v2/alerts --data-urlencode 'filter=namespace="staging"' > "$ev/alertmanager-alerts.json"
if [ -n "$fired" ]; then
  record "fast-burn alert time-to-fire (staging, DB cut)" "$fired"
else
  log "alert did not reach Alertmanager within 15 minutes"
fi
cleanup
trap - EXIT

t_fix=$(epoch)
until [ "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" 'https://orders.staging.localhost/orders?limit=1')" = 200 ]; do sleep 2; done
recovered=$(( $(epoch) - t_fix ))

cat > "$ev/summary.md" <<EOF
# Error-budget burn: $(ts)

| Measure | Value |
|---|---|
| Fault | staging database unreachable (CiliumNetworkPolicy ingressDeny + DB pod restart) |
| OrdersApiErrorBudgetFastBurn active in Alertmanager after | ${fired:-did not fire within 900} s |
| Service answered 200 again after fault removed | ${recovered} s |
| Staging error budget remaining (30 d) after | $(prom 'orders:error_budget_remaining:ratio30d{namespace="staging"}') |
| Runbook followed | docs/runbooks/error-budget-fast-burn.md |

Raw: run.log, alertmanager-alerts.json
EOF
log "evidence: ${ev#"$ROOT"/}"
