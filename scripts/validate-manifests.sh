#!/usr/bin/env bash
# Offline checks of everything Argo CD will apply: helm lint, render, and schema validation
# (Kubernetes and CRD schemas). Used by CI and by `make check`.
set -euo pipefail
cd "$(dirname "$0")/.."

CHART=apps/orders-api/chart
PLACEHOLDER=sha256:0000000000000000000000000000000000000000000000000000000000000000
# CRD schemas from the datreeio catalog, pinned to a commit so validation is reproducible.
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/3b743852b824013b4c6f16fbe7668882adb3e9af/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
KC=(kubeconform -strict -summary -schema-location default -schema-location "$CRD_SCHEMAS")

for env in staging production; do
  values="apps/orders-api/values-$env.yaml"
  digest="$(sed -nE 's/^  digest: "?([^"]*)"?.*/\1/p' "$values")"
  set_digest=()
  if [ -z "$digest" ]; then
    echo "note: $env has no digest pinned yet; validating with a placeholder"
    set_digest=(--set "image.digest=$PLACEHOLDER")
  elif ! [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "error: $values has an invalid digest: $digest" >&2
    exit 1
  fi
  echo "== $env"
  helm lint "$CHART" -f "$values" ${set_digest[@]+"${set_digest[@]}"} --quiet
  helm template orders-api "$CHART" -n "$env" -f "$values" ${set_digest[@]+"${set_digest[@]}"} | "${KC[@]}" -
done

echo "== platform/"
"${KC[@]}" -ignore-filename-pattern 'values/' platform/
