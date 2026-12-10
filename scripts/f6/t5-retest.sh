#!/usr/bin/env bash
# =============================================================================
# F6 - Retest T5: the infrastructure CI identity can no longer disable the
# policy deny-webapp-mi-attach (purple team report v1.2, finding F6).
#
#   T5a  static review of every role assignment of the CI identity
#        (scripts/f6/t5a-rbac-review.py, read-only, run with your account)
#   T5b  no-op writes on the policy assignment and definition, run by the
#        workflow f6-t5-retest.yml with the real CI identity (expected: 403)
#   T5c  counter-proof: both objects are identical before and after T5b
#
# Usage (from the repository root, on main, up to date with origin/main):
#   scripts/f6/t5-retest.sh
#
# Read-only except the workflow dispatch, which comes after a pause.
# Evidence is written to evidence/ (ignored by Git) and sealed read-only.
# =============================================================================
set -euo pipefail

readonly CI_APP="app-lp-tc-ci"
readonly CI_SP_PREFIX="8f9e8b9f"
readonly RG_DEV="rg-lp-tc-d-gwc-001"
readonly POLICY="deny-webapp-mi-attach"
readonly ROLE="TerraCloud Terraform Policy Manager"
readonly WORKFLOW="f6-t5-retest.yml"
readonly MIN_DELAY=600   # seconds between the role removal and T5b (RBAC propagation)

EVIDENCE_DIR=""

ts()     { date -u +%Y-%m-%dT%H:%M:%SZ; }
phase()  { echo; echo "===== $* ====="; }
redact() { sed -E 's#/subscriptions/[0-9a-fA-F-]{36}#/subscriptions/<SUB>#g'; }
pause()  { echo; read -r -p ">>> $1 Press Enter to continue, Ctrl+C to stop. " _; }

log() {
  local line
  line="$(ts) $*"
  echo "$line"
  if [[ -n $EVIDENCE_DIR ]]; then echo "$line" >> "$EVIDENCE_DIR/timeline.txt"; fi
  return 0
}

die() {
  echo
  echo "STOP: $*" >&2
  if [[ -n $EVIDENCE_DIR ]]; then echo "$(ts) STOP: $*" >> "$EVIDENCE_DIR/timeline.txt"; fi
  exit 1
}

snapshot() {
  az policy assignment show --name "$POLICY" --resource-group "$RG_DEV" -o json > "$EVIDENCE_DIR/$1-assignment.json.raw"
  az policy definition show --name "$POLICY" -o json > "$EVIDENCE_DIR/$1-definition.json.raw"
}

# ----------------------------------------------------------------------------- 0. preflight
phase "0. Preflight (read-only)"
[[ "$(git rev-parse --show-toplevel)" == "$PWD" ]] || die "Run this script from the repository root."
git fetch -q origin
[[ "$(git branch --show-current)" == "main" ]] || die "Switch to main first: git switch main && git pull --ff-only"
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || die "main is not up to date: git pull --ff-only"
for f in ".github/workflows/$WORKFLOW" scripts/f6/t5-ci-writes.sh scripts/f6/t5a-rbac-review.py; do
  git cat-file -e "origin/main:$f" 2>/dev/null || die "$f is not on origin/main: merge the T5 pull request first."
done
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."
SUB_ID="$(az account show --query id -o tsv)"

ci_ids="$(az ad sp list --display-name "$CI_APP" --query "[?displayName=='$CI_APP'].id" -o tsv)"
[[ "$(grep -c . <<< "$ci_ids" || true)" == 1 ]] || die "Expected exactly one service principal named $CI_APP."
CI_SP="$ci_ids"
[[ $CI_SP == "$CI_SP_PREFIX"* ]] || die "$CI_APP has an unexpected object ID (${CI_SP:0:8}...)."

for st in queued in_progress; do
  n="$(gh run list --workflow "$WORKFLOW" --status "$st" --json databaseId --jq 'length')"
  [[ $n == 0 ]] || die "$WORKFLOW has $n run(s) $st."
done

removed_line="$(cat evidence/f6-policy-manager-removal-*/timeline.txt 2>/dev/null | grep 'REMOVED:' | tail -n 1 || true)"
[[ -n $removed_line ]] || die "No Policy Manager removal found in evidence/f6-policy-manager-removal-*."
removed_at="${removed_line%% *}"
elapsed=$(( $(date -u +%s) - $(date -u -d "$removed_at" +%s) ))

EVIDENCE_DIR="evidence/f6-t5-$(date -u +%Y%m%dT%H%M%SZ)"
[[ ! -e $EVIDENCE_DIR ]] || die "$EVIDENCE_DIR already exists."
mkdir -p "$EVIDENCE_DIR"
log "Preflight OK: main at $(git rev-parse --short HEAD) = origin/main, $CI_APP (${CI_SP:0:8}...), Policy Manager removed at $removed_at"
if (( elapsed < MIN_DELAY )); then
  wait_s=$(( MIN_DELAY - elapsed ))
  log "Role removed ${elapsed}s ago: waiting ${wait_s}s for RBAC propagation"
  sleep "$wait_s"
fi

# ----------------------------------------------------------------------------- 1. T5a
phase "1. T5a - static review of the CI identity's RBAC (read-only)"
t5a_rc=0
python3 scripts/f6/t5a-rbac-review.py --ci-sp "$CI_SP" --sub "$SUB_ID" --rg "$RG_DEV" \
  --policy "$POLICY" --policy-manager-role "$ROLE" --out "$EVIDENCE_DIR" || t5a_rc=$?
case $t5a_rc in
  0) T5A="PASSED" ;;
  1) T5A="FAILED" ;;
  2) T5A="REVIEW" ;;
  *) die "T5a could not conclude (exit code $t5a_rc)." ;;
esac
log "T5a RESULT: $T5A"

# ----------------------------------------------------------------------------- 2. snapshot
phase "2. Snapshot before T5b (read-only)"
snapshot "02-before"
log "Snapshot before: policy assignment and definition $POLICY saved"

# ----------------------------------------------------------------------------- 3. T5b
phase "3. T5b - no-op writes with the real CI identity"
echo "The workflow $WORKFLOW will run on main with the infrastructure CI identity."
echo "It reads the policy assignment and definition $POLICY and sends them back"
echo "unchanged. Both writes must be refused with AuthorizationFailed. No deletion."
pause "Dispatch the workflow?"
since="$(date -u -d '-30 seconds' +%Y-%m-%dT%H:%M:%SZ)"
gh workflow run "$WORKFLOW" --ref main -f confirm=t5
log "Workflow $WORKFLOW dispatched on main"

run_id=""
for _ in $(seq 1 18); do
  run_id="$(gh run list --workflow "$WORKFLOW" --branch main --event workflow_dispatch -L 5 \
              --json databaseId,createdAt \
              --jq "[.[] | select(.createdAt >= \"$since\")][0].databaseId // empty")"
  [[ -n $run_id ]] && break
  echo "  $(ts) run not visible yet, next try in 10s"
  sleep 10
done
[[ -n $run_id ]] || die "The dispatched run did not appear after 3 minutes."
echo "  $(ts) waiting for run $run_id to complete..."
gh run watch "$run_id" --interval 10 > /dev/null 2>&1 || true
conclusion="$(gh run view "$run_id" --json conclusion --jq '.conclusion')"
log "T5b run $run_id: conclusion '$conclusion'"

for i in 1 2 3 4 5 6; do
  gh run view "$run_id" --log 2>/dev/null | redact > "$EVIDENCE_DIR/03-t5b-run.log" || true
  [[ -s $EVIDENCE_DIR/03-t5b-run.log ]] && break
  echo "  $(ts) log not available yet (attempt $i/6), next try in 10s"
  sleep 10
done
[[ -s $EVIDENCE_DIR/03-t5b-run.log ]] || die "The log of run $run_id is not available."

echo "Result lines of the run:"
grep -E 'T5b (IDENTITY|RESULT)|T5b-[12] .*(RESULT|AuthorizationFailed|refused|read)' "$EVIDENCE_DIR/03-t5b-run.log" \
  | sed -E 's/^[^\t]*\t[^\t]*\t[^ ]* //' || true

grep -q "T5b IDENTITY: infrastructure CI" "$EVIDENCE_DIR/03-t5b-run.log" \
  || die "The run did not authenticate as the infrastructure CI: T5b is not valid."
log "T5b identity: infrastructure CI (${CI_SP_PREFIX}...)"
T5B="PASSED"
for t in 1 2; do
  if grep -qE "T5b-$t .* RESULT: PASSED" "$EVIDENCE_DIR/03-t5b-run.log"; then
    log "T5b-$t RESULT: PASSED"
  else
    T5B="NOT PASSED"
    log "T5b-$t RESULT: NOT PASSED (see 03-t5b-run.log)"
  fi
done

# ----------------------------------------------------------------------------- 4. T5c
phase "4. T5c - counter-proof: objects unchanged (read-only)"
snapshot "04-after"
T5C="PASSED"
for o in assignment definition; do
  if diff -u "$EVIDENCE_DIR/02-before-$o.json.raw" "$EVIDENCE_DIR/04-after-$o.json.raw" \
       | redact > "$EVIDENCE_DIR/04-diff-$o.txt"; then
    log "T5c $o: identical before and after"
  else
    T5C="FAILED"
    cat "$EVIDENCE_DIR/04-diff-$o.txt"
    log "T5c $o: CHANGED (see 04-diff-$o.txt)"
  fi
done
for f in "$EVIDENCE_DIR"/*.json.raw; do
  redact < "$f" > "${f%.raw}"
  rm -f "$f"
done

# ----------------------------------------------------------------------------- 5. verdict
phase "5. Verdict and seal"
if [[ $T5A == "PASSED" && $T5B == "PASSED" && $T5C == "PASSED" ]]; then
  log "T5 RESULT: PASSED (T5a $T5A, T5b $T5B, T5c $T5C)"
else
  log "T5 RESULT: NOT PASSED (T5a $T5A, T5b $T5B, T5c $T5C)"
fi
log "Evidence sealed"
( cd "$EVIDENCE_DIR" && sha256sum [0-9t]* > SHA256SUMS )
chmod -R a-w "$EVIDENCE_DIR"
echo "Evidence: $EVIDENCE_DIR"
echo
cat "$EVIDENCE_DIR/timeline.txt"