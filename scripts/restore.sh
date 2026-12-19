#!/usr/bin/env bash
# Restore a pg_dump (custom format) into an environment's database, with writes stopped.
# Usage: scripts/restore.sh [production|staging] [FILE]
#
# Default FILE: the newest dump written BEFORE this cluster's namespace existed, i.e. by the
# previous cluster. Dumps of the fresh cluster (its first CronJob runs minutes after `make up`)
# hold only synthetic traffic and are never picked by default.
#
# Steps:
#   1. block database port 5432 for every pod (CiliumNetworkPolicy): nothing writes during the restore;
#      the API answers 503 meanwhile and the SLI counts that, as it should
#   2. end the open connections, pg_restore --clean --if-exists in one transaction
#   3. unblock, run the migrations, so the schema matches the running code again
. "$(dirname "$0")/lib.sh"

ns="${1:-production}"
file="${2:-}"
dir="$ROOT/backups/$ns"
if [ -z "$file" ]; then
  created="$(kubectl get namespace "$ns" -o jsonpath='{.metadata.creationTimestamp}')"
  file="$(python3 - "$dir" "$created" <<'PY'
import datetime, glob, os, sys
cut = datetime.datetime.fromisoformat(sys.argv[2].replace("Z", "+00:00")).timestamp()
old = [f for f in glob.glob(os.path.join(sys.argv[1], "orders-*.dump")) if os.path.getmtime(f) < cut]
print(max(old, key=os.path.getmtime) if old else "")
PY
)"
  [ -n "$file" ] || die "no dump in backups/$ns/ older than this cluster ($created); pass a FILE explicitly: $(ls "$dir" 2>/dev/null | tail -3 | tr '\n' ' ')"
fi
[ -s "$file" ] || die "dump not found or empty: $file"

kubectl -n "$ns" wait --for=condition=Ready pod/orders-db-0 --timeout=300s >/dev/null
log "restoring $(basename "$file") ($(wc -c < "$file" | tr -d ' ') bytes) into $ns"
t0=$(epoch)

unblock() { kubectl -n "$ns" delete ciliumnetworkpolicy restore-block-db --ignore-not-found >/dev/null; }
trap unblock EXIT
kubectl apply -f - >/dev/null <<YAML
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: restore-block-db
  namespace: $ns
  labels: { purpose: restore }
spec:
  endpointSelector:
    matchLabels: { app.kubernetes.io/name: orders-db }
  ingressDeny:
    - fromEntities: [all]
      toPorts:
        - ports: [{ port: "5432", protocol: TCP }]
YAML
sleep 2 # policy reaches the node's datapath

# psql_db SQL: run one statement in the database, print the bare result.
psql_db() {
  printf '%s\n' "$1" | kubectl -n "$ns" exec -i orders-db-0 -- sh -c \
    'PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atq -v ON_ERROR_STOP=1 -f -'
}
psql_db "select count(pg_terminate_backend(pid)) from pg_stat_activity where datname = current_database() and pid <> pg_backend_pid()" >/dev/null
kubectl -n "$ns" exec -i orders-db-0 -- sh -c \
  'PGPASSWORD="$POSTGRES_PASSWORD" pg_restore -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists --no-owner --single-transaction' \
  < "$file"
# Read while writes are still blocked: exactly what the dump brought back.
count="$(psql_db "select count(*) from orders")"
newest="$(psql_db "select coalesce(to_char(max(created_at) at time zone 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"'), 'none') from orders")"
unblock
log "data restored in $(( $(epoch) - t0 ))s; database open again"

pod="$(kubectl -n "$ns" get pods -l app.kubernetes.io/name=orders-api --field-selector=status.phase=Running -o name | head -1)"
[ -n "$pod" ] || die "no running orders-api pod to run the migrations from"
kubectl -n "$ns" exec "$pod" -c orders-api -- /orders-api migrate
log "migrations applied"

log "restore complete in $(( $(epoch) - t0 ))s; orders in $ns: $count; newest order: $newest"
echo "RESTORED_FILE=$file"
echo "RESTORED_ORDERS=$count"
echo "RESTORED_NEWEST_ORDER_AT=$newest"
