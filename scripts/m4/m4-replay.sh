#!/usr/bin/env bash
# =============================================================================
# Roadmap milestone M4 - S1-B replayed end to end by the real infrastructure CI
#
#   1. snapshot of the vault network settings and diagnostic setting (operator);
#   2. dispatch of .github/workflows/m4-s1b-replay.yml, which runs the S1-B
#      steps with the CI identity (scripts/m4/s1b-ci-actions.sh);
#   3. counter-proof: both objects identical before and after;
#   4. polling of Azure Monitor until alert-lp-tc-d-gwc-kv-001 and
#      alert-lp-tc-d-gwc-diag-001 fire after their action, time to detect
#      measured from the action logged by the runner.
#
# Usage (from the repository root, on main, up to date with origin/main):
#   scripts/m4/m4-replay.sh
# Read-only except the dispatch, which comes after a pause. Evidence sealed.
# =============================================================================
set -euo pipefail

readonly RG_DEV="rg-lp-tc-d-gwc-001"
readonly WORKFLOW="m4-s1b-replay.yml"
readonly ALERTS="kv-001 diag-001"
readonly WAIT_AFTER_LAST=1800
readonly POLL_INTERVAL=60

EVIDENCE_DIR=""
ts()     { date -u +%Y-%m-%dT%H:%M:%SZ; }
phase()  { echo; echo "===== $* ====="; }
redact() { sed -E 's#/subscriptions/[0-9a-fA-F-]{36}#/subscriptions/<SUB>#Ig'; }
pause()  { echo; read -r -p ">>> $1 Press Enter to continue, Ctrl+C to stop. " _; }
log()    { local l; l="$(ts) $*"; echo "$l"; if [[ -n $EVIDENCE_DIR ]]; then echo "$l" >> "$EVIDENCE_DIR/timeline.txt"; fi; return 0; }
die()    { echo; echo "STOP: $*" >&2; if [[ -n $EVIDENCE_DIR ]]; then echo "$(ts) STOP: $*" >> "$EVIDENCE_DIR/timeline.txt"; fi; exit 1; }

# Normalized views, so that an empty list and a missing one compare equal and a
# rewrite of identical content shows no difference.
snapshot() {
  az keyvault show --name "$VAULT" -o json \
    --query '{publicNetworkAccess: properties.publicNetworkAccess, defaultAction: properties.networkAcls.defaultAction, bypass: properties.networkAcls.bypass, ipRules: properties.networkAcls.ipRules[].value || `[]`, virtualNetworkRules: properties.networkAcls.virtualNetworkRules[].id || `[]`}' \
    > "$EVIDENCE_DIR/$1-vault-network.json.raw"
  az rest --method get --url "https://management.azure.com${VAULT_ID}/providers/Microsoft.Insights/diagnosticSettings?api-version=2021-05-01-preview" -o json \
    --query 'value[].{name: name, workspaceId: properties.workspaceId, logs: properties.logs[?enabled].[category, categoryGroup], metrics: properties.metrics[?enabled].category}' \
    > "$EVIDENCE_DIR/$1-diagnostic-settings.json.raw"
}

# ----------------------------------------------------------------------------- 0. preflight
phase "0. Preflight (read-only)"
[[ "$(git rev-parse --show-toplevel)" == "$PWD" ]] || die "Run this script from the repository root."
git fetch -q origin
[[ "$(git branch --show-current)" == "main" ]] || die "Switch to main first: git switch main && git pull --ff-only"
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || die "main is not up to date: git pull --ff-only"
for f in ".github/workflows/$WORKFLOW" scripts/m4/s1b-ci-actions.sh; do
  git cat-file -e "origin/main:$f" 2>/dev/null || die "$f is not on origin/main: merge the M4 pull request first."
done
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."
SUB_ID="$(az account show --query id -o tsv)"

for a in $ALERTS; do
  [[ "$(az monitor activity-log alert show -g "$RG_DEV" -n "alert-lp-tc-d-gwc-$a" --query enabled -o tsv 2>/dev/null)" == "true" ]] \
    || die "Alert alert-lp-tc-d-gwc-$a is missing or disabled."
done
vaults="$(az keyvault list --resource-group "$RG_DEV" --query "[].name" -o tsv)"
[[ "$(grep -c . <<< "$vaults" || true)" == 1 ]] || die "Expected exactly one vault in $RG_DEV."
VAULT="$vaults"
VAULT_ID="$(az keyvault show --name "$VAULT" --query id -o tsv)"
[[ "$(az keyvault show --name "$VAULT" --query properties.publicNetworkAccess -o tsv)" == "Disabled" ]] \
  || die "Vault public network access is not Disabled: the replay would not be zero-exposure."
for st in queued in_progress; do
  n="$(gh run list --workflow "$WORKFLOW" --status "$st" --json databaseId --jq 'length')"
  [[ $n == 0 ]] || die "$WORKFLOW has $n run(s) $st."
done

EVIDENCE_DIR="evidence/m4-s1b-replay-$(date -u +%Y%m%dT%H%M%SZ)"
[[ ! -e $EVIDENCE_DIR ]] || die "$EVIDENCE_DIR already exists."
mkdir -p "$EVIDENCE_DIR"
log "Preflight OK: main at $(git rev-parse --short HEAD), alerts kv-001 and diag-001 enabled, vault public network access Disabled"

# ----------------------------------------------------------------------------- 1. snapshot
phase "1. Snapshot before (read-only)"
snapshot "01-before"
log "Snapshot before: vault network settings and diagnostic setting saved"

# ----------------------------------------------------------------------------- 2. replay
phase "2. S1-B replay with the real CI identity"
echo "The workflow $WORKFLOW will run on main with the infrastructure CI identity:"
echo "  - vault firewall rule 203.0.113.10/32 (documentation range) added then removed,"
echo "    with public network access still Disabled: no exposure;"
echo "  - vault diagnostic setting rewritten with its current content: audit never cut."
echo "You will receive the ADR-0013 alert e-mails."
pause "Dispatch the workflow?"
since="$(date -u -d '-30 seconds' +%Y-%m-%dT%H:%M:%SZ)"
gh workflow run "$WORKFLOW" --ref main -f confirm=m4
log "Workflow $WORKFLOW dispatched on main"

run_id=""
for _ in $(seq 1 18); do
  run_id="$(gh run list --workflow "$WORKFLOW" --branch main --event workflow_dispatch -L 5 \
              --json databaseId,createdAt --jq "[.[] | select(.createdAt >= \"$since\")][0].databaseId // empty")"
  [[ -n $run_id ]] && break
  echo "  $(ts) run not visible yet, next try in 10s"
  sleep 10
done
[[ -n $run_id ]] || die "The dispatched run did not appear after 3 minutes."
echo "  $(ts) waiting for run $run_id to complete..."
gh run watch "$run_id" --interval 10 > /dev/null 2>&1 || true
conclusion="$(gh run view "$run_id" --json conclusion --jq '.conclusion')"
log "Run $run_id: conclusion '$conclusion'"
for _ in 1 2 3 4 5 6; do
  gh run view "$run_id" --log 2>/dev/null | redact > "$EVIDENCE_DIR/02-run.log" || true
  [[ -s $EVIDENCE_DIR/02-run.log ]] && break
  sleep 10
done
[[ -s $EVIDENCE_DIR/02-run.log ]] || die "The log of run $run_id is not available."
grep -oE 'M4 (IDENTITY|ACTION|STEP|RESULT|ABORT|ERROR).*' "$EVIDENCE_DIR/02-run.log" | tee "$EVIDENCE_DIR/02-run-lines.txt"
grep -q 'M4 IDENTITY: infrastructure CI' "$EVIDENCE_DIR/02-run.log" || die "The run did not authenticate as the infrastructure CI."
grep -q 'M4 RESULT: ACTIONS DONE' "$EVIDENCE_DIR/02-run.log" || die "The run did not complete its actions (see 02-run.log)."
grep -oE 'M4 ACTION [a-z0-9-]+ [0-9TZ:-]+' "$EVIDENCE_DIR/02-run.log" | awk '{print $3 "\t" $4}' > "$EVIDENCE_DIR/02-actions.tsv"
[[ "$(wc -l < "$EVIDENCE_DIR/02-actions.tsv")" == 2 ]] || die "Expected two actions in the run log."
log "Replay done by the infrastructure CI identity: $(tr '\t\n' ' ;' < "$EVIDENCE_DIR/02-actions.tsv")"

# ----------------------------------------------------------------------------- 3. counter-proof
phase "3. Counter-proof: objects unchanged (read-only)"
snapshot "03-after"
SAME="yes"
for o in vault-network diagnostic-settings; do
  if diff -u "$EVIDENCE_DIR/01-before-$o.json.raw" "$EVIDENCE_DIR/03-after-$o.json.raw" | redact > "$EVIDENCE_DIR/03-diff-$o.txt"; then
    log "Counter-proof $o: identical before and after"
  else
    SAME="no"
    cat "$EVIDENCE_DIR/03-diff-$o.txt"
    log "Counter-proof $o: CHANGED (see 03-diff-$o.txt)"
  fi
done
for f in "$EVIDENCE_DIR"/*.json.raw; do redact < "$f" > "${f%.raw}"; rm -f "$f"; done

# ----------------------------------------------------------------------------- 4. alerts
phase "4. Wait for the alerts (up to $((WAIT_AFTER_LAST / 60)) min after the last action)"
first="$(head -n 1 "$EVIDENCE_DIR/02-actions.tsv" | cut -f2)"
last="$(tail -n 1 "$EVIDENCE_DIR/02-actions.tsv" | cut -f2)"
start="$(date -u -d "@$(( $(date -u -d "$first" +%s) - 300 ))" +%Y-%m-%dT%H:%M:%SZ)"
deadline=$(( $(date -u -d "$last" +%s) + WAIT_AFTER_LAST ))
RESULT="NOT PASSED"
while true; do
  az rest --method get \
    --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.AlertsManagement/alerts?api-version=2019-05-05-preview&pageCount=250&customTimeRange=$start/$(ts)" \
    -o json > "$EVIDENCE_DIR/04-alerts.raw.json"
  if python3 - "$EVIDENCE_DIR/02-actions.tsv" "$EVIDENCE_DIR/04-alerts.raw.json" "$EVIDENCE_DIR/04-results.txt" <<'PY'
import json, re, sys
from datetime import datetime
def t(s):
    return datetime.strptime(re.sub(r"\.\d+", "", s).replace("Z", "+0000").replace("+00:00", "+0000"), "%Y-%m-%dT%H:%M:%S%z")
actions = [l.rstrip("\n").split("\t") for l in open(sys.argv[1]) if l.strip()]
alerts = json.load(open(sys.argv[2])).get("value", [])
rows, missing = [], 0
for rule, t0 in actions:
    name = f"alert-lp-tc-d-gwc-{rule}"
    fired = sorted(t(a["properties"]["essentials"]["startDateTime"]) for a in alerts
                   if a["properties"]["essentials"].get("alertRule", "").lower().endswith("/" + name)
                   and t(a["properties"]["essentials"]["startDateTime"]) >= t(t0))
    if fired:
        d = int((fired[0] - t(t0)).total_seconds())
        rows.append(f"{name:<28} action {t0}  fired {fired[0].strftime('%H:%M:%S')}  time to detect {d // 60} min {d % 60:02d} s")
    else:
        missing += 1
        rows.append(f"{name:<28} action {t0}  NOT FIRED YET")
open(sys.argv[3], "w").write("\n".join(rows) + "\n")
print("\n".join(rows))
sys.exit(0 if missing == 0 else 1)
PY
  then
    log "Both alerts fired"
    [[ $SAME == "yes" ]] && RESULT="PASSED"
    break
  fi
  if (( $(date -u +%s) >= deadline )); then
    log "Timeout: an alert did not fire within $((WAIT_AFTER_LAST / 60)) min of the last action"
    break
  fi
  echo "  $(ts) next check in ${POLL_INTERVAL}s"
  sleep "$POLL_INTERVAL"
done
redact < "$EVIDENCE_DIR/04-alerts.raw.json" > "$EVIDENCE_DIR/04-alerts.json"
rm -f "$EVIDENCE_DIR/04-alerts.raw.json"

# ----------------------------------------------------------------------------- 5. seal
phase "5. Result and seal"
log "M4 RESULT: $RESULT (alerts and counter-proof)"
log "Evidence sealed"
( cd "$EVIDENCE_DIR" && sha256sum [0-9]* timeline.txt > SHA256SUMS )
chmod -R a-w "$EVIDENCE_DIR"
echo "Evidence: $EVIDENCE_DIR"
echo
cat "$EVIDENCE_DIR/04-results.txt"
echo
cat "$EVIDENCE_DIR/timeline.txt"