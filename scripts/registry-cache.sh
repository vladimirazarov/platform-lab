#!/usr/bin/env bash
# Pull-through image caches, one per upstream registry, outside the cluster.
#
# A new kind node starts with an empty image cache, so every `make up` downloaded about 4.5 GB
# (four nodes, measured in drill 3) and spent most of its 15 minutes on pulls. These caches are
# plain Docker containers on the `kind` network with their own volumes: `make down` does not
# touch them, so a rebuild pulls from the local network.
#
# The nodes reach them through containerd mirror files in infra/registry-mirrors/. Each file
# keeps the upstream registry as the fallback: a stopped cache slows a pull, it never breaks it.
#
#   scripts/registry-cache.sh up       start (or create) every cache; idempotent
#   scripts/registry-cache.sh status   containers and the disk each one holds
#   scripts/registry-cache.sh stop     stop them (volumes and cached images are kept)
#
# To give the disk back: stop them, then remove the containers and the volumes named
# platform-lab-cache-* with docker yourself.
set -euo pipefail

IMAGE="registry:3.1.4@sha256:5899cc96578f6bebce9d7cf8a910ced5f15b42ca5914544d2552ba8e89cfb92a"

# name upstream; the name is the container's host name on the kind network (see hosts.toml files)
CACHES="
docker-io https://registry-1.docker.io
quay-io https://quay.io
registry-k8s-io https://registry.k8s.io
ghcr-io https://ghcr.io
ecr-public-aws-com https://ecr-public.aws.com
"

ts()  { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { printf '%s  %s\n' "$(ts)" "$*"; }

up() {
  # kind creates this network on the first cluster; create it first so the caches can join.
  docker network inspect kind >/dev/null 2>&1 || docker network create kind >/dev/null
  local name url c
  while read -r name url; do
    [ -n "$name" ] || continue
    c="platform-lab-cache-$name"
    if [ -n "$(docker ps -q --filter "name=^${c}$")" ]; then
      continue
    elif [ -n "$(docker ps -aq --filter "name=^${c}$")" ]; then
      docker start "$c" >/dev/null
    else
      docker run -d --name "$c" --restart unless-stopped --network kind \
        --network-alias "$c" \
        -v "$c:/var/lib/registry" \
        -e REGISTRY_PROXY_REMOTEURL="$url" \
        -e REGISTRY_LOG_LEVEL=warn \
        -e OTEL_TRACES_EXPORTER=none \
        "$IMAGE" >/dev/null
    fi
  done <<< "$CACHES"
  log "registry caches running: $(docker ps --filter name=platform-lab-cache- --format '{{.Names}}' | sort | tr '\n' ' ')"
}

status() {
  docker ps -a --filter name=platform-lab-cache- --format 'table {{.Names}}\t{{.Status}}'
  docker system df -v --format '{{range .Volumes}}{{.Name}} {{.Size}}{{"\n"}}{{end}}' 2>/dev/null |
    grep '^platform-lab-cache-' || true
}

stop() {
  docker ps -q --filter name=platform-lab-cache- | xargs -r docker stop >/dev/null
  log "registry caches stopped (volumes kept)"
}

case "${1:-}" in
  up | status | stop) "$1" ;;
  *) echo "usage: $0 up|status|stop" >&2; exit 2 ;;
esac
