#!/usr/bin/env bash
# Run the backup CronJob once, now, and wait for it. Usage: scripts/backup-now.sh [production|staging]
. "$(dirname "$0")/lib.sh"

ns="${1:-production}"
job="orders-db-backup-manual-$(date +%s)"
kubectl -n "$ns" create job "$job" --from=cronjob/orders-db-backup >/dev/null
log "started $ns/$job"
kubectl -n "$ns" wait --for=condition=complete "job/$job" --timeout=300s >/dev/null || die "backup job failed: kubectl -n $ns logs job/$job"
kubectl -n "$ns" logs "job/$job" | tail -1
