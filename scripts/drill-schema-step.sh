#!/usr/bin/env bash
# Drill 4 helper: one step of the schema change against production, under k6 load.
#
#   scripts/drill-schema-step.sh NAME promote vX.Y.Z   tag main's HEAD and push the tag
#   scripts/drill-schema-step.sh NAME rollback         make rollback-production
#
# Runs k6 (RATE it/s, default 30, for DURATION, default 10m) across the step, waits until production's Rollout is
# Healthy on a new stable ReplicaSet, then records into docs/drills/evidence/<time>-schema-NAME/:
# the k6 summary, server-side 5xx and requests over the window, AnalysisRuns, `\d orders` and the
# applied migrations.
. "$(dirname "$0")/lib.sh"

name="${1:?name}" action="${2:?promote|rollback}" tag="${3:-}"
RATE="${RATE:-30}"
NS=production
ev="$(evidence_dir "schema-$name")"
exec > >(tee "$ev/run.log") 2>&1
ensure_ca

psql_q() {
  printf '%s\n' "$1" | kubectl -n $NS exec -i orders-db-0 -- sh -c \
    'psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -q -v ON_ERROR_STOP=1 -f -'
}
stable() { kubectl -n $NS get rollout orders-api -o jsonpath='{.status.stableRS}'; }

before="$(stable)"
t0=$(epoch)
scripts/k6.sh orders.js "$RATE" "${DURATION:-10m}" production "$ev/k6-summary.json" &
k6_pid=$!
sleep 30

case "$action" in
  promote)
    [ -n "$tag" ] || die "promote needs a tag"
    git -C "$ROOT" tag -a "$tag" -m "$tag: drill 4, $name" && git -C "$ROOT" push -q origin "$tag"
    log "pushed tag $tag" ;;
  rollback)
    make -C "$ROOT" rollback-production ;;
  *) die "unknown action $action" ;;
esac
t_action=$(epoch)

while :; do
  s="$(kubectl -n $NS get rollout orders-api -o jsonpath='{.status.phase} {.status.stableRS} {.status.currentPodHash}')"
  read -r phase st cur <<< "$s"
  if [ "$phase" = Healthy ] && [ "$st" = "$cur" ] && [ "$st" != "$before" ]; then break; fi
  if [ "$phase" = Degraded ]; then log "Rollout Degraded: $(kubectl -n $NS get rollout orders-api -o jsonpath='{.status.message}')"; break; fi
  [ $(( $(epoch) - t_action )) -lt 900 ] || die "production not Healthy on a new version within 15 min"
  sleep 3
done
t_done=$(epoch)
log "production $phase on $st (was $before), $(( t_done - t_action ))s after the $action"
log "waiting for k6 to finish its ${DURATION:-10m}"
wait "$k6_pid" || true
window=$(( $(epoch) - t0 ))

kubectl -n $NS get analysisruns -o yaml > "$ev/analysisruns.yaml"
{ psql_q '\d orders'; psql_q 'select name, applied_at from schema_migrations order by name'; } > "$ev/schema.txt"
errs="$(prom "sum(increase(http_requests_total{job=\"orders-api\",namespace=\"production\",code=~\"5..\"}[${window}s]))")"
total="$(prom "sum(increase(http_requests_total{job=\"orders-api\",namespace=\"production\"}[${window}s]))")"
cat > "$ev/summary.md" <<EOF
# Schema change, $name ($action${tag:+ $tag}): $(ts)

| Measure | Value |
|---|---|
| Stable ReplicaSet before -> after | $before -> $st ($phase) |
| Time from the $action to production Healthy on the new version | $(( t_done - t_action )) s |
| Server-side 5xx / requests over the window (${window} s) | ${errs} / ${total} |
| Load | k6 ${RATE} it/s; client-side numbers in k6-summary.json |

Raw: run.log, k6-summary.json, analysisruns.yaml, schema.txt
EOF
cat "$ev/summary.md"
