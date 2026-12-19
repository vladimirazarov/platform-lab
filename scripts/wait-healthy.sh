#!/usr/bin/env bash
# Wait until every Argo CD Application is Synced and Healthy and both APIs answer 200 through the
# Gateway with a certificate that verifies against the lab CA. Fails 15 minutes after LAB_START
# (set by `make up` to its own start, so the budget covers cluster creation too), or 15 minutes
# from now when run alone.
. "$(dirname "$0")/lib.sh"

deadline=$(( ${LAB_START:-$(epoch)} + 900 ))
log "waiting for Argo CD applications"
until kubectl -n argocd get applications.argoproj.io root >/dev/null 2>&1; do sleep 5; done

while :; do
  rows="$(kubectl -n argocd get applications.argoproj.io \
    -o jsonpath='{range .items[*]}{.metadata.name}={.status.sync.status}/{.status.health.status}{"\n"}{end}')"
  pending="$(grep -v '=Synced/Healthy$' <<<"$rows" || true)"
  [ -z "$pending" ] && break
  if [ "$(epoch)" -gt "$deadline" ]; then
    echo "$rows"
    die "not healthy within 15 minutes of the start"
  fi
  log "pending: $(tr '\n' ' ' <<<"$pending")"
  sleep 15
done
log "all applications Synced/Healthy"

ensure_ca
for host in orders.localhost orders.staging.localhost; do
  code=""
  until [ "$code" = 200 ]; do
    [ "$(epoch)" -gt "$deadline" ] && die "https://$host did not answer 200 (last: ${code:-none})"
    sleep 3
    code=$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" "https://$host/orders?limit=1" || true)
  done
  log "https://$host/orders -> 200 (certificate verified against the lab CA)"
done
urls
