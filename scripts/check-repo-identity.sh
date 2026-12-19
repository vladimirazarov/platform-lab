#!/usr/bin/env bash
# The repository's own address appears where it must be literal: Argo CD repoURLs, the chart's
# image repository, runbook links, the tofu default. This check fails if any of them names another
# repository than EXPECTED (owner/name), so a fork or rename cannot half-work.
# Usage: scripts/check-repo-identity.sh owner/name   (CI passes $GITHUB_REPOSITORY)
set -euo pipefail
cd "$(dirname "$0")/.."
expected="${1:?usage: $0 owner/name}"
expected="$(tr '[:upper:]' '[:lower:]' <<<"$expected")"

# Only files tracked in Git: caches such as infra/.terraform hold other projects' URLs.
bad="$(git ls-files -z -- 'platform/*.yaml' 'apps/*.yaml' 'infra/*.tf' 'docs/*.md' README.md |
  xargs -0 grep -noiE '(github\.com/|ghcr\.io/)[a-z0-9._-]+/[a-z0-9._-]+' |
  grep -viE "(github\.com|ghcr\.io)/${expected}(\.git)?$" |
  grep -viE 'github\.com/(prometheus-community|argoproj|argoproj-labs|cilium|kubernetes-sigs|grafana|yannh|datreeio|cert-manager|rhysd|aquasecurity|actions|docker|azure|opentofu|gitleaks|golangci|kubernetes)/' |
  grep -viE 'ghcr\.io/(argoproj-labs|grafana)/' || true)"
if [ -n "$bad" ]; then
  echo "references to another repository than $expected:"
  echo "$bad"
  echo "fix: grep -rl 'OLD/NAME' platform apps infra docs README.md | xargs sed -i 's|OLD/NAME|$expected|g'"
  exit 1
fi
echo "repository identity: every reference is $expected"
