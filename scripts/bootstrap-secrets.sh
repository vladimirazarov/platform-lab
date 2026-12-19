#!/usr/bin/env bash
# Create namespaces and Secrets from the local secrets file (.lab/secrets.env, never committed).
# Idempotent: safe to run again; values only change if the file changes.
set -euo pipefail

: "${SECRETS_FILE:?SECRETS_FILE must point to the local secrets env file}"
# shellcheck disable=SC1090
source "$SECRETS_FILE"

apply() { kubectl apply -f - >/dev/null; }

for ns in staging production; do
  kubectl create namespace "$ns" --dry-run=client -o yaml | apply
  kubectl label namespace "$ns" --overwrite \
    platform-lab/environment="$ns" \
    pod-security.kubernetes.io/warn=restricted \
    pod-security.kubernetes.io/audit=restricted >/dev/null
done
kubectl create namespace monitoring --dry-run=client -o yaml | apply

# Database credentials, one Secret per environment.
kubectl -n staging create secret generic orders-db \
  --from-literal=username=orders \
  --from-literal=password="$STAGING_DB_PASSWORD" \
  --from-literal=database=orders \
  --dry-run=client -o yaml | apply
kubectl -n production create secret generic orders-db \
  --from-literal=username=orders \
  --from-literal=password="$PRODUCTION_DB_PASSWORD" \
  --from-literal=database=orders \
  --dry-run=client -o yaml | apply

kubectl -n monitoring create secret generic grafana-admin \
  --from-literal=admin-user=admin \
  --from-literal=admin-password="$GRAFANA_ADMIN_PASSWORD" \
  --dry-run=client -o yaml | apply

echo "bootstrap secrets: applied (staging/orders-db, production/orders-db, monitoring/grafana-admin)"
