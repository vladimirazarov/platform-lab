#!/usr/bin/env bash
# Commit-to-production time of the version production runs now, and its three parts:
#
#   start   = committer time of the source commit on main that produced the image
#             (Source-Commit-Time trailer written by the release workflow)
#   pinned  = committer time of the staging pin commit (CI + build + scan done)
#   tagged  = creation time of the tag that promoted it (a person decided)
#   end     = lastTransitionTime of the production Rollout's "Completed" condition, provided the
#             Rollout's stable pods run that digest
#
#   pipeline = pinned - start   tagging wait = tagged - pinned   promotion = end - tagged
. "$(dirname "$0")/lib.sh"
cd "$ROOT" || exit 1
git fetch --quiet origin main

digest="$(git show origin/main:platform/apps/orders-api-production.yaml | sed -nE 's/^ +value: "?(sha256:[0-9a-f]{64})"? # promoted-digest$/\1/p')"
[ -n "$digest" ] || die "production has no digest"
pin="$(git log origin/main --format=%H -S "$digest" -- apps/orders-api/values-staging.yaml | tail -1)"
[ -n "$pin" ] || die "no staging pin commit for $digest"
src_time="$(git log -1 --format=%B "$pin" | sed -nE 's/^Source-Commit-Time: (.*)$/\1/p')"
src="$(git log -1 --format=%B "$pin" | sed -nE 's/^Source-Commit: (.*)$/\1/p')"

image="$(kubectl -n production get rollout orders-api -o jsonpath='{.spec.template.spec.containers[0].image}')"
[[ "$image" == *"$digest" ]] || die "production Rollout is not on $digest yet"
[ "$(rollout_state production | cut -d'|' -f1)" = Healthy ] || die "production Rollout is not Healthy yet"
done_time="$(kubectl -n production get rollout orders-api -o jsonpath='{.status.conditions[?(@.type=="Completed")].lastTransitionTime}')"

secs="$(python3 - "$src_time" "$done_time" <<'PY'
import sys, datetime as d
a, b = (d.datetime.fromisoformat(x.replace("Z", "+00:00")) for x in sys.argv[1:])
print(int((b - a).total_seconds()))
PY
)"
pin_time="$(git log -1 --format=%cI "$pin")"
promo="$(git log origin/main --format=%H --grep '^chore(production): promote' -S "$digest" -1 -- platform/apps/orders-api-production.yaml)"
tag="$(git log -1 --format=%B "$promo" 2>/dev/null | sed -nE 's/^Promoted-Tag: (.*)$/\1/p')"
git fetch --quiet origin tag "$tag" 2>/dev/null || true
tag_time="$(git for-each-ref "refs/tags/$tag" --format='%(creatordate:iso-strict)')"
parts="$(python3 - "$src_time" "$pin_time" "$tag_time" "$done_time" <<'PY'
import sys, datetime as d
t = [d.datetime.fromisoformat(x.replace("Z", "+00:00")) if x else None for x in sys.argv[1:]]
diff = lambda a, b: str(int((b - a).total_seconds())) if a and b else "n/a"
print(diff(t[0], t[1]), diff(t[1], t[2]), diff(t[2], t[3]))
PY
)"
read -r pipeline wait promotion <<<"$parts"
log "pipeline (commit -> staging pin): ${pipeline}s; waiting for tag ${tag:-?}: ${wait}s; promotion + production canary: ${promotion}s"
record "commit-to-staging-pin time (${src::7})" "$pipeline"
log "source commit ${src::7} at $src_time -> production Completed at $done_time"
record "commit-to-production time (${src::7})" "$secs"
