#!/usr/bin/env bash
# Drill 3: full rebuild. Destroy everything, rebuild from Git, restore production from the newest
# backup. Measures:
#   RTO (measured) = time from `make down` start until production serves the restored data
#                  = make down + make up + restore + first successful read
#   Data loss      = time: newest order before the destroy minus newest order in the restored
#                    database (read before synthetic traffic writes new ones), compared with the
#                    RPO target. Order counts are shown too but include synthetic writes.
. "$(dirname "$0")/lib.sh"

ev="$(evidence_dir full-rebuild)"
exec > >(tee "$ev/run.log") 2>&1
ensure_ca
NS=production
psql_q() { kubectl -n $NS exec orders-db-0 -- sh -c "psql -h 127.0.0.1 -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\" -Atc \"$1\""; }

newest_dump() { ls -1 "$ROOT/backups/$NS"/orders-*.dump 2>/dev/null | sort | tail -1 || true; }
[ -n "$(newest_dump)" ] || die "no backup yet in backups/$NS; wait for the CronJob or run make backup-now"

# Read immediately before the destroy, and pick the dump at the same moment.
dump="$(newest_dump)"
before_count="$(psql_q 'select count(*) from orders')"
before_last="$(psql_q "select to_char(max(created_at) at time zone 'utc','YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') from orders")"
log "before: $before_count orders, newest at $before_last; newest dump $(basename "$dump")"

t0=$(epoch)
log "make down"
make -C "$ROOT" down
t_down=$(epoch)
log "make up"
make -C "$ROOT" up
t_up=$(epoch)
log "restore"
"$ROOT/scripts/restore.sh" $NS "$dump" | tee "$ev/restore.log"
t_restore=$(epoch)

# Recovered = production answers a read of restored data through the Gateway.
some_id="$(psql_q 'select id from orders order by created_at limit 1')"
until [ "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" "https://orders.localhost/orders/$some_id")" = 200 ]; do sleep 2; done
t_ok=$(epoch)

after_count="$(grep '^RESTORED_ORDERS=' "$ev/restore.log" | cut -d= -f2)"
after_last="$(grep '^RESTORED_NEWEST_ORDER_AT=' "$ev/restore.log" | cut -d= -f2)"
loss_s="$(python3 -c 'import sys,datetime as d; p=lambda x: d.datetime.strptime(x,"%Y-%m-%dT%H:%M:%SZ"); print(int((p(sys.argv[1])-p(sys.argv[2])).total_seconds()))' "$before_last" "$after_last" 2>/dev/null || echo n/a)"
dump_time="$(basename "$dump" | sed -E 's/orders-([0-9]{8})T([0-9]{2})([0-9]{2})([0-9]{2})Z.dump/\1 \2:\3:\4/')"
record "RTO (down+up+restore+first read)" $(( t_ok - t0 ))

cat > "$ev/summary.md" <<EOF
# Full rebuild: $(ts)

| Measure | Value |
|---|---|
| make down | $(( t_down - t0 )) s |
| make up (cluster, platform, both environments healthy) | $(( t_up - t_down )) s |
| Restore of $(basename "$dump") | $(( t_restore - t_up )) s |
| First read of restored data through the Gateway | $(( t_ok - t_restore )) s after restore |
| **RTO (measured)** | **$(( t_ok - t0 )) s** |
| Backup used, taken at (UTC) | ${dump_time} |
| Orders before destroy | ${before_count} (newest ${before_last}) |
| Orders right after restore | ${after_count} (newest ${after_last}) |
| **Data loss (time)** | **${loss_s} s** of orders: newest before minus newest restored |
| RPO target | 15 min (backup interval) + dump duration |

Raw: run.log, restore.log
EOF
log "evidence: ${ev#"$ROOT"/}"
