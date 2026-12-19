#!/usr/bin/env bash
# Release demo against staging, entirely through Git (Argo CD applies, Argo Rollouts decides):
#
#   1. good release : new revision, 0 % injected errors  -> 10 % -> 50 % -> 100 %, promoted
#   2. bad release  : new revision, 50 % injected errors -> 10 %, analysis fails, aborted,
#                     traffic back to stable; then the bad commit is reverted in Git
#
# Measures automatic rollback time = from the first observation of canary weight > 0 on the
# HTTPRoute to the first observation of canary weight 0 after the abort (polled; the measured
# sampling period, about 3 s, is reported with the result as its precision).
#
# Usage: scripts/demo.sh [--bad-only] [--evidence]
#   --evidence  also write logs and a summary to docs/drills/evidence/<time>-bad-release/
. "$(dirname "$0")/lib.sh"

NS=staging
VALUES="$ROOT/apps/orders-api/values-staging.yaml"
BAD_RATE="0.5"
bad_only=false
evidence=""
for a in "$@"; do
  case "$a" in
    --bad-only) bad_only=true ;;
    --evidence) evidence="$(evidence_dir bad-release)" ;;
    *) die "unknown argument $a" ;;
  esac
done
if [ -n "$evidence" ]; then
  exec > >(tee "$evidence/run.log") 2>&1
fi

preflight() {
  cd "$ROOT" || exit 1
  [ "$(git rev-parse --abbrev-ref HEAD)" = main ] || die "check out main first"
  git diff --quiet && git diff --cached --quiet || die "working tree has uncommitted changes"
  git pull --ff-only --quiet origin main
  local s; s="$(rollout_state $NS)"
  [ "${s%%|*}" = Healthy ] || die "staging rollout is not Healthy ($s); fix that first"
  kubectl -n load get deploy synthetic-traffic >/dev/null || die "synthetic traffic is not running"
  ensure_ca
}

canary_weight() {
  kubectl -n $NS get httproute orders-api -o jsonpath='{.spec.rules[0].backendRefs[1].weight}'
}

# release DESCRIPTION ERROR_RATE: commit a values change that creates a new pod template revision.
release() {
  local desc="$1" rate="$2" stamp
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  sed -i.bak -E "s|^(  platform-lab/release: ).*$|\1\"$stamp\"|; s|^(  errorRate: ).*$|\1\"$rate\"|" "$VALUES"
  rm -f "$VALUES.bak"
  git add "$VALUES"
  git commit --quiet -m "chore(demo): release to staging ($desc)" -m "Fault-Error-Rate: $rate"
  git push --quiet origin HEAD:main
  log "pushed $(git rev-parse --short HEAD): $desc (FAULT_ERROR_RATE=$rate)"
  argo_refresh orders-api-$NS
}

# watch_rollout: print every state change; set RESULT, T_FIRST_TRAFFIC, T_TRAFFIC_BACK.
watch_rollout() {
  local old_hash="$1" deadline last="" s phase step weight stable current now
  deadline=$(( $(epoch) + 900 ))
  RESULT="" T_FIRST_TRAFFIC="" T_TRAFFIC_BACK="" SAMPLES=0 T_WATCH_START=$(epoch)
  while [ "$(epoch)" -lt "$deadline" ]; do
    SAMPLES=$(( SAMPLES + 1 ))
    s="$(rollout_state $NS)"; weight="$(canary_weight || echo '?')"
    IFS='|' read -r phase step _ stable current <<<"$s"
    now=$(epoch)
    if [ "$s|$weight" != "$last" ]; then
      log "phase=$phase step=$step route-canary-weight=${weight:-0} stable=$stable current=$current"
      last="$s|$weight"
    fi
    if [ "$current" != "$old_hash" ] && [ -z "$T_FIRST_TRAFFIC" ] && [ "${weight:-0}" -gt 0 ] 2>/dev/null; then
      T_FIRST_TRAFFIC=$now
    fi
    if [ "$phase" = Degraded ] && [ "${weight:-0}" = 0 ]; then
      T_TRAFFIC_BACK=$now; RESULT=aborted; return
    fi
    if [ "$phase" = Healthy ] && [ "$current" != "$old_hash" ] && [ "$stable" = "$current" ]; then
      RESULT=promoted; return
    fi
    sleep 2
  done
  RESULT="timeout"
}

good_release() {
  log "== 1. good release"
  local before; before="$(rollout_state $NS | cut -d'|' -f5)"
  local t0; t0=$(epoch)
  release "good" "0"
  watch_rollout "$before"
  [ "$RESULT" = promoted ] || die "expected promotion, got $RESULT"
  record "demo good release push->promoted" $(( $(epoch) - t0 ))
}

bad_release() {
  log "== 2. bad release (${BAD_RATE} of requests fail)"
  local before; before="$(rollout_state $NS | cut -d'|' -f5)"
  release "bad, injected errors" "$BAD_RATE"
  local bad_commit; bad_commit="$(git rev-parse HEAD)"
  watch_rollout "$before"
  [ "$RESULT" = aborted ] || die "expected abort, got $RESULT"
  local rb=$(( T_TRAFFIC_BACK - T_FIRST_TRAFFIC ))
  # Each loop runs two kubectl calls plus a 2 s sleep; both ends of the interval carry that error.
  local period; period="$(python3 -c "print(round(($T_TRAFFIC_BACK - $T_WATCH_START) / max($SAMPLES, 1), 1))")"
  log "aborted: bad version served traffic for ${rb}s (first canary weight > 0 -> weight 0; sampled every ${period}s)"
  record "automatic rollback time (staging)" "$rb"

  if [ -n "$evidence" ]; then
    kubectl -n $NS get analysisruns.argoproj.io -o yaml > "$evidence/analysisruns.yaml"
    kubectl -n $NS get rollout orders-api -o yaml > "$evidence/rollout.yaml"
    {
      echo "# Bad release: $(ts)"
      echo
      echo "| Measure | Value |"
      echo "|---|---|"
      echo "| Bad commit | \`${bad_commit::7}\` (FAULT_ERROR_RATE=${BAD_RATE}) |"
      echo "| Result | ${RESULT} |"
      echo "| Automatic rollback time | ${rb} s (measured sampling period ${period} s: precision ± ${period} s at each end) |"
      echo "| Staging error ratio, 5 m window, at abort | $(prom 'orders:sli_errors:ratio_rate5m{namespace="staging"}') |"
      echo "| Staging error budget remaining (since \`make up\`, max 30 d) | $(prom 'orders:error_budget_remaining:ratio30d{namespace="staging"}') |"
      echo "| Production error ratio, 5 m window | $(prom 'orders:sli_errors:ratio_rate5m{namespace="production"}') |"
      echo
      echo "Raw: run.log, analysisruns.yaml, rollout.yaml"
    } > "$evidence/summary.md"
  fi

  log "reverting the bad commit in Git (Git must describe what runs)"
  git revert --no-commit "$bad_commit"
  git commit --quiet -m "revert(demo): withdraw bad release ${bad_commit::7}" -m "Reverts: $bad_commit"
  git push --quiet origin HEAD:main
  argo_refresh orders-api-$NS
  local t0; t0=$(epoch)
  until [ "$(rollout_state $NS | cut -d'|' -f1)" = Healthy ]; do
    [ $(( $(epoch) - t0 )) -gt 300 ] && die "staging did not return to Healthy after the revert"
    sleep 2
  done
  log "staging Healthy again on the stable version ($(( $(epoch) - t0 ))s after the revert push)"
}

preflight
$bad_only || good_release
bad_release
log "done${evidence:+; evidence in ${evidence#"$ROOT"/}}"
