#!/usr/bin/env bash
# Run a k6 script from load/ in Docker on the kind network (no k6 install needed).
# Usage: scripts/k6.sh SCRIPT RATE DURATION ENV [SUMMARY_JSON]
. "$(dirname "$0")/lib.sh"

script="${1:?script}" rate="${2:-50}" duration="${3:-5m}" env="${4:-production}"
summary="${5:-$ROOT/load/results/$(date -u +%Y%m%dT%H%M%SZ)-$env.json}"
mkdir -p "$(dirname "$summary")"

node_ip="$(docker inspect -f '{{.NetworkSettings.Networks.kind.IPAddress}}' "$CLUSTER-control-plane")"
[ -n "$node_ip" ] || die "cannot find $CLUSTER-control-plane on the kind network"

log "k6 $script: $rate it/s for $duration against $env (Envoy at $node_ip:8443)"
docker run --rm --network kind \
  -v "$ROOT/load:/load:ro" -v "$(dirname "$summary"):/out" \
  -e ENV="$env" -e RATE="$rate" -e DURATION="$duration" -e NODE_IP="$node_ip" \
  grafana/k6:2.4.0@sha256:d41bb79cd8de5a7ad619b53570e3712633e8bff0937010a5c6c57a4747e7a276 \
  run --quiet --summary-export "/out/$(basename "$summary")" "/load/$script" || true
log "summary: ${summary#"$ROOT"/}"
