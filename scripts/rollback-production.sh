#!/usr/bin/env bash
# Manual rollback of production: revert the newest promotion commit and push.
# Argo CD applies the previous digest; Argo Rollouts releases it like any other version.
# Measures time from push to production Healthy on the previous digest.
. "$(dirname "$0")/lib.sh"
cd "$ROOT" || exit 1

[ "$(git rev-parse --abbrev-ref HEAD)" = main ] || die "check out main first"
git diff --quiet && git diff --cached --quiet || die "working tree has uncommitted changes"
git pull --ff-only --quiet origin main

commit="$(git log --format=%H --grep '^chore(production): promote' -1 -- platform/apps/orders-api-production.yaml)"
[ -n "$commit" ] || die "no promotion commit found"
log "reverting $(git log --format='%h %s' -1 "$commit")"
git revert --no-commit "$commit"
git commit --quiet -m "revert(production): roll back $(git log -1 --format=%s "$commit" | sed -E 's/^chore\(production\): //')" -m "Reverts: $commit"
want="$(sed -nE 's/^ +value: "?(sha256:[0-9a-f]{64})"? # promoted-digest$/\1/p' platform/apps/orders-api-production.yaml)"
git push --quiet origin HEAD:main
t0=$(epoch)
argo_refresh orders-api-production

until kubectl -n production get rollout orders-api -o jsonpath='{.spec.template.spec.containers[0].image}' | grep -q "$want" &&
      [ "$(rollout_state production | cut -d'|' -f1)" = Healthy ]; do
  [ $(( $(epoch) - t0 )) -gt 1200 ] && die "production not Healthy on ${want:7:12} after 20 minutes"
  sleep 3
done
record "manual rollback time (production, push->Healthy)" $(( $(epoch) - t0 ))
