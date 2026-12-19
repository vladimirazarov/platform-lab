#!/usr/bin/env bash
# Drill 2: node loss under load.
#
# 10 minutes of k6 load against production. At minute 3 the worker running the most
# production orders-api pods is stopped (docker stop = the machine is gone, not drained).
# At minute 8 it is started again. Measured:
#   - client-side failure rate (k6 server_errors: status >= 500 or no response)
#   - server-side SLI error ratio and error-budget spend over the drill window (Prometheus)
#   - blackhole window: time until the victim's pods leave the Service endpoints (until then the
#     Gateway still sends them requests that fail)
#   - recovery: time until as many pods are Ready on surviving nodes as were Ready in total
#     before the stop (not minReplicas: under load the HPA runs more, and the survivors alone
#     usually already hold the minimum, which would make the number meaningless)
. "$(dirname "$0")/lib.sh"

RATE="${RATE:-50}"
NS=production
ev="$(evidence_dir node-loss)"
exec > >(tee "$ev/run.log") 2>&1
ensure_ca

victim="$(kubectl -n $NS get pods -l app.kubernetes.io/name=orders-api -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' |
  grep -v control-plane | sort | uniq -c | sort -rn | head -1 | awk '{print $2}')"
[ -n "$victim" ] || die "no orders-api pod runs on a worker"
# ready_pods [exclude-node]: Ready orders-api pods, optionally not counting one node.
ready_pods() {
  kubectl -n $NS get pods -l app.kubernetes.io/name=orders-api -o json |
    V="${1:-}" python3 -c 'import json,sys,os; v=os.environ["V"]; d=json.load(sys.stdin)["items"]; print(sum(1 for p in d if p["spec"].get("nodeName")!=v and any(c["type"]=="Ready" and c["status"]=="True" for c in p["status"].get("conditions",[]))))'
}
# victim_endpoints: ready endpoints of the stable Service that sit on the victim node.
victim_endpoints() {
  kubectl -n $NS get endpointslices -l kubernetes.io/service-name=orders-api-stable -o json |
    V="$victim" python3 -c 'import json,sys,os; v=os.environ["V"]; print(sum(1 for s in json.load(sys.stdin)["items"] for e in (s.get("endpoints") or []) if e.get("nodeName")==v and e.get("conditions",{}).get("ready")))'
}
log "victim node: $victim ($(kubectl -n $NS get pods -l app.kubernetes.io/name=orders-api --field-selector spec.nodeName="$victim" --no-headers | wc -l | tr -d ' ') orders-api pods)"
kubectl get pods -A -o wide --field-selector spec.nodeName="$victim" > "$ev/pods-on-victim-before.txt"

budget_before="$(prom 'orders:error_budget_remaining:ratio30d{namespace="production"}')"
t_start=$(epoch)
scripts/k6.sh orders.js "$RATE" 10m production "$ev/k6-summary.json" &
k6_pid=$!

sleep 180
target="$(ready_pods)"
log "stopping $victim; $target orders-api pods Ready before the stop"

docker stop "$victim" >/dev/null
t_stop=$(epoch)

# Pods on an unreachable node stay Ready in the API until the node controller marks the node
# NotReady (node-monitor-grace-period) and only then leave the endpoints; they are replaced after
# tolerationSeconds (30 s in this chart). Measure both instead of assuming them.
blackhole="" recovered=""
while [ $(( $(epoch) - t_stop )) -lt 300 ]; do
  if [ -z "$blackhole" ] && [ "$(victim_endpoints)" -eq 0 ]; then
    blackhole=$(( $(epoch) - t_stop ))
    log "victim's pods out of the Service endpoints ${blackhole}s after the stop"
  fi
  if [ -z "$recovered" ] && [ "$(ready_pods "$victim")" -ge "$target" ]; then
    recovered=$(( $(epoch) - t_stop ))
    log "$target Ready orders-api pods on surviving nodes, ${recovered}s after the stop"
  fi
  [ -n "$blackhole" ] && [ -n "$recovered" ] && break
  sleep 2
done
[ -n "$recovered" ] || log "$target Ready pods on surviving nodes NOT reached within 300 s"
sleep $(( 300 - ($(epoch) - t_stop) > 0 ? 300 - ($(epoch) - t_stop) : 0 ))

log "starting $victim again"
docker start "$victim" >/dev/null
wait "$k6_pid" || true
t_end=$(epoch)
window=$(( t_end - t_start ))

kubectl -n $NS get pods -o wide > "$ev/pods-after.txt"
budget_after="$(prom 'orders:error_budget_remaining:ratio30d{namespace="production"}')"
errs="$(prom "sum(increase(http_requests_total{job=\"orders-api\",namespace=\"production\",code=~\"5..\"}[${window}s]))")"
total="$(prom "sum(increase(http_requests_total{job=\"orders-api\",namespace=\"production\"}[${window}s]))")"
client="$(python3 -c 'import json,sys; m=json.load(open(sys.argv[1]))["metrics"]; print(m["server_errors"]["value"])' "$ev/k6-summary.json" 2>/dev/null || echo n/a)"
# Client failures in error-budget terms: failed requests / (0.5 % of a 30-day month at this rate).
# The server-side SLI misses requests that never reached a pod; this number does not.
client_budget="$(python3 -c 'import json,sys; m=json.load(open(sys.argv[1]))["metrics"]; r=m["http_reqs"]["rate"]; f=m["server_errors"]["passes"]; print(f"{f} failed = {100*f/(0.005*r*30*86400):.3f} % of a 30-day budget at {r:.0f} req/s")' "$ev/k6-summary.json" 2>/dev/null || echo n/a)"

cat > "$ev/summary.md" <<EOF
# Node loss under load: $(ts)

| Measure | Value |
|---|---|
| Load | ${RATE} iterations/s for 10 min (k6, constant arrival rate) |
| Stopped node | ${victim} at +180 s, started again at +$(( t_stop - t_start + 300 )) s |
| Victim's pods left the Service endpoints after (blackhole window) | ${blackhole:-not within 300} s |
| Ready pods back to the pre-stop count (${target}) on surviving nodes after | ${recovered:-not reached in 300} s |
| Client-side failure rate (k6: >= 500 or no response) | ${client} |
| Client-side failures in budget terms | ${client_budget} |
| Server-side 5xx / requests during drill | ${errs} / ${total} |
| Error budget remaining (server-side SLI, since \`make up\`) before -> after | ${budget_before} -> ${budget_after} |

The server-side SLI does not see requests the Gateway could not deliver; the client-side rows do.
Only a worker is stopped: the control-plane node (Gateway, database, Prometheus) is a single
point of failure by design of this lab (see README, Known limits).

Raw: run.log, k6-summary.json, pods-on-victim-before.txt, pods-after.txt
EOF
log "evidence: ${ev#"$ROOT"/}"
