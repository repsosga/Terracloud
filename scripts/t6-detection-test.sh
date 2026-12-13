#!/usr/bin/env bash
# =============================================================================
# T6 - Detection test of the security alerts (bootstrap/security-alerts.tf)
#
# Roadmap milestone M4: a replayed action raises an alert, with a measured time
# to detect. One benign, free action per rule, on throwaway objects:
#   rbac-write / rbac-delete   Reader for the operator on a test resource group
#   lock-delete                CanNotDelete lock on that group, then deleted
#   policy-def-write           test definition t6-deny-nsg (deny NSGs named t6-deny-*)
#   policy-assign-write        assignment of that definition to the test group
#   policy-deny                NSG creation denied by that assignment (retried until
#                              the assignment is effective; an NSG is free)
#   policy-exempt-write        exemption on that assignment
#   policy-assign-delete / policy-def-delete   removal of the test policy
#   mi-changes                 temporary tag on id-lp-tc-d-gwc-001, then removed
# Then it polls Azure Monitor (Alerts Management API) until every rule has fired
# after its action, or 30 minutes after the last action.
#
# Usage (from the repository root): scripts/alerts/t6-detection-test.sh
# An EXIT trap removes every test object, even after Ctrl+C.
# Evidence is written to evidence/ (ignored by Git) and sealed read-only.
# =============================================================================
set -euo pipefail

readonly SEC_RG="rg-lp-tc-d-gwc-sec-001"
readonly DEV_RG="rg-lp-tc-d-gwc-001"
readonly IDENTITY="id-lp-tc-d-gwc-001"
readonly TEST_RG="rg-lp-tc-d-gwc-t6-001"
readonly LOCATION="germanywestcentral"
readonly TEST_LOCK="lock-lp-tc-d-gwc-t6-001"
readonly TEST_POLICY="t6-deny-nsg"
readonly TEST_EXEMPTION="t6-exemption"
readonly TEST_TAG="t6-detection-test"
readonly RULES="rbac-write rbac-delete lock-delete policy-def-write policy-assign-write policy-deny policy-exempt-write policy-assign-delete policy-def-delete mi-changes"
readonly WAIT_AFTER_LAST=1800   # seconds
readonly POLL_INTERVAL=60       # seconds

EVIDENCE_DIR=""
TEST_STARTED=0
RA_ID=""
ASSIGNMENT_ID=""

ts()     { date -u +%Y-%m-%dT%H:%M:%SZ; }
phase()  { echo; echo "===== $* ====="; }
redact() { sed -E 's#/subscriptions/[0-9a-fA-F-]{36}#/subscriptions/<SUB>#Ig'; }
pause()  { echo; read -r -p ">>> $1 Press Enter to continue, Ctrl+C to stop. " _; }
log()    { local l; l="$(ts) $*"; echo "$l"; if [[ -n $EVIDENCE_DIR ]]; then echo "$l" >> "$EVIDENCE_DIR/timeline.txt"; fi; return 0; }
die()    { echo; echo "STOP: $*" >&2; if [[ -n $EVIDENCE_DIR ]]; then echo "$(ts) STOP: $*" >> "$EVIDENCE_DIR/timeline.txt"; fi; exit 1; }

# Record the start time of the action that should trigger a rule.
action() { echo -e "$1\t$(ts)\t$2" >> "$EVIDENCE_DIR/01-actions.tsv"; log "ACTION $1: $2"; }

# True if the test tag is on the identity. Azure CLI prints nothing (not "null")
# when a query result is null, so the presence is checked on the whole tag map.
has_test_tag() {
  az resource show --ids "$IDENTITY_ID" --query tags -o json 2>/dev/null \
    | python3 -c 'import json, sys
text = sys.stdin.read().strip()
tags = (json.loads(text) if text else None) or {}
sys.exit(0 if sys.argv[1] in tags else 1)' "$TEST_TAG"
}

cleanup() {
  [[ $TEST_STARTED -eq 1 ]] || return 0
  set +e
  echo; echo "----- cleanup of the test objects -----"
  az resource update --ids "$IDENTITY_ID" --remove "tags.$TEST_TAG" -o none 2>/dev/null
  az policy exemption delete --name "$TEST_EXEMPTION" --scope "$TEST_RG_ID" -o none 2>/dev/null
  az policy assignment delete --name "$TEST_POLICY" --scope "$TEST_RG_ID" -o none 2>/dev/null
  az policy definition delete --name "$TEST_POLICY" -o none 2>/dev/null
  [[ -n $RA_ID ]] && az role assignment delete --ids "$RA_ID" -o none 2>/dev/null
  az lock delete --name "$TEST_LOCK" --resource-group "$TEST_RG" -o none 2>/dev/null
  az group delete --name "$TEST_RG" --yes -o none 2>/dev/null
  local left=""
  [[ "$(az group exists --name "$TEST_RG")" == "true" ]] && left+=" $TEST_RG"
  az policy definition show --name "$TEST_POLICY" -o none 2>/dev/null && left+=" policy:$TEST_POLICY"
  has_test_tag && left+=" tag:$TEST_TAG"
  if [[ -z $left ]]; then log "Cleanup OK: no test object left"; else log "CLEANUP INCOMPLETE:$left"; fi
  TEST_STARTED=0
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# ----------------------------------------------------------------------------- 0. preflight
phase "0. Preflight (read-only)"
[[ "$(git rev-parse --show-toplevel)" == "$PWD" ]] || die "Run this script from the repository root."
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."
SUB_ID="$(az account show --query id -o tsv)"
ME="$(az ad signed-in-user show --query id -o tsv)"
IDENTITY_ID="$(az identity show --name "$IDENTITY" --resource-group "$DEV_RG" --query id -o tsv)"
TEST_RG_ID="/subscriptions/$SUB_ID/resourceGroups/$TEST_RG"

for r in $RULES; do
  [[ "$(az monitor activity-log alert show -g "$SEC_RG" -n "alert-lp-tc-d-gwc-$r-001" --query enabled -o tsv 2>/dev/null)" == "true" ]] \
    || die "Rule alert-lp-tc-d-gwc-$r-001 is missing or disabled."
done
[[ "$(az group exists --name "$TEST_RG")" == "false" ]] || die "$TEST_RG already exists: leftover of a previous run, delete it first."
az policy definition show --name "$TEST_POLICY" -o none 2>/dev/null && die "Policy definition $TEST_POLICY already exists: leftover, delete it first."
if has_test_tag; then die "Tag $TEST_TAG already on the identity: leftover."; fi

TAGS_JSON="$(az group show --name "$SEC_RG" --query tags -o json)"
mapfile -t TAG_ARGS < <(python3 -c 'import json,sys,datetime
t=json.loads(sys.argv[1]); t["expires-on"]=datetime.date.today().isoformat()
print("\n".join(f"{k}={v}" for k,v in t.items()))' "$TAGS_JSON")

EVIDENCE_DIR="evidence/t6-detection-$(date -u +%Y%m%dT%H%M%SZ)"
[[ ! -e $EVIDENCE_DIR ]] || die "$EVIDENCE_DIR already exists."
mkdir -p "$EVIDENCE_DIR"
: > "$EVIDENCE_DIR/01-actions.tsv"
log "Preflight OK: 10 rules enabled, no leftover, tags: ${TAG_ARGS[*]}"

echo
echo "The test creates throwaway objects ($TEST_RG, policy $TEST_POLICY, a temporary lock,"
echo "a Reader assignment for you), tags $IDENTITY for a few seconds, then removes everything."
echo "You will receive about ten alert e-mails. Nothing billable is created."
pause "Start the test?"
TEST_STARTED=1

# ----------------------------------------------------------------------------- 1. actions
phase "1. Actions"
az group create --name "$TEST_RG" --location "$LOCATION" --tags "${TAG_ARGS[@]}" -o none
log "Test resource group created"

action rbac-write "Reader for the operator on $TEST_RG"
RA_ID="$(az role assignment create --assignee-object-id "$ME" --assignee-principal-type User \
          --role Reader --scope "$TEST_RG_ID" --query id -o tsv)"
action rbac-delete "removal of that assignment"
az role assignment delete --ids "$RA_ID" -o none
RA_ID=""

az lock create --name "$TEST_LOCK" --lock-type CanNotDelete --resource-group "$TEST_RG" -o none
action lock-delete "deletion of $TEST_LOCK"
az lock delete --name "$TEST_LOCK" --resource-group "$TEST_RG" -o none

action policy-def-write "creation of definition $TEST_POLICY"
az policy definition create --name "$TEST_POLICY" --mode All \
  --display-name "T6 detection test - deny NSGs named t6-deny-*" \
  --rules '{"if":{"allOf":[{"field":"type","equals":"Microsoft.Network/networkSecurityGroups"},{"field":"name","like":"t6-deny-*"}]},"then":{"effect":"deny"}}' \
  -o none
action policy-assign-write "assignment of $TEST_POLICY to $TEST_RG"
ASSIGNMENT_ID="$(az policy assignment create --name "$TEST_POLICY" --policy "$TEST_POLICY" --scope "$TEST_RG_ID" --query id -o tsv)"

# A new assignment takes a few minutes to be enforced: retry until the denial.
denied=0
for i in $(seq 1 30); do
  t0="$(ts)"
  if out="$(az network nsg create --name t6-deny-nsg-001 --resource-group "$TEST_RG" --location "$LOCATION" \
              --tags "${TAG_ARGS[@]}" -o none 2>&1)"; then
    echo "  $(ts) assignment not enforced yet (attempt $i/30): NSG created, deleting it, next try in 60s"
    az network nsg delete --name t6-deny-nsg-001 --resource-group "$TEST_RG"
    sleep 60
  elif grep -q 'RequestDisallowedByPolicy' <<< "$out" && grep -q "$TEST_POLICY" <<< "$out"; then
    echo -e "policy-deny\t$t0\tNSG creation denied by $TEST_POLICY (attempt $i)" >> "$EVIDENCE_DIR/01-actions.tsv"
    log "ACTION policy-deny: NSG creation denied by $TEST_POLICY at $t0 (attempt $i)"
    denied=1
    break
  else
    redact <<< "$out"
    die "Unexpected answer to the NSG creation (not a denial by $TEST_POLICY)."
  fi
done
[[ $denied -eq 1 ]] || die "The test assignment was not enforced after 30 attempts."

action policy-exempt-write "exemption on the test assignment"
az policy exemption create --name "$TEST_EXEMPTION" --policy-assignment "$ASSIGNMENT_ID" \
  --exemption-category Waiver --scope "$TEST_RG_ID" -o none
az policy exemption delete --name "$TEST_EXEMPTION" --scope "$TEST_RG_ID" -o none

action policy-assign-delete "deletion of the test assignment"
az policy assignment delete --name "$TEST_POLICY" --scope "$TEST_RG_ID" -o none
action policy-def-delete "deletion of the test definition"
az policy definition delete --name "$TEST_POLICY" -o none

action mi-changes "temporary tag $TEST_TAG on $IDENTITY"
az resource update --ids "$IDENTITY_ID" --set "tags.$TEST_TAG=$(ts)" -o none
az resource update --ids "$IDENTITY_ID" --remove "tags.$TEST_TAG" -o none
LAST_ACTION="$(ts)"
log "All actions done"

cleanup
trap - EXIT

# ----------------------------------------------------------------------------- 2. wait for the alerts
phase "2. Wait for the alerts (up to $((WAIT_AFTER_LAST / 60)) min after the last action)"
FIRST_ACTION="$(head -n 1 "$EVIDENCE_DIR/01-actions.tsv" | cut -f2)"
WINDOW_START="$(date -u -d "@$(( $(date -u -d "$FIRST_ACTION" +%s) - 300 ))" +%Y-%m-%dT%H:%M:%SZ)"
deadline=$(( $(date -u -d "$LAST_ACTION" +%s) + WAIT_AFTER_LAST ))
while true; do
  az rest --method get \
    --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.AlertsManagement/alerts?api-version=2019-05-05-preview&pageCount=250&customTimeRange=$WINDOW_START/$(ts)" \
    -o json > "$EVIDENCE_DIR/02-alerts.raw.json"
  if python3 - "$EVIDENCE_DIR/01-actions.tsv" "$EVIDENCE_DIR/02-alerts.raw.json" "$EVIDENCE_DIR/03-results.txt" <<'PY'
import json, sys
from datetime import datetime
import re
def t(s):  # second precision is enough; Azure returns up to 7 fractional digits
    return datetime.strptime(re.sub(r"\.\d+", "", s).replace("Z", "+0000").replace("+00:00", "+0000"), "%Y-%m-%dT%H:%M:%S%z")
actions = [l.rstrip("\n").split("\t") for l in open(sys.argv[1]) if l.strip()]
alerts = json.load(open(sys.argv[2])).get("value", [])
rows, missing = [], 0
for rule, t0, what in actions:
    name = f"alert-lp-tc-d-gwc-{rule}-001"
    fired = sorted(t(a["properties"]["essentials"]["startDateTime"]) for a in alerts
                   if a["properties"]["essentials"].get("alertRule", "").lower().endswith("/" + name)
                   and t(a["properties"]["essentials"]["startDateTime"]) >= t(t0))
    if fired:
        d = int((fired[0] - t(t0)).total_seconds())
        rows.append(f"{name:<45} action {t0}  fired {fired[0].strftime('%H:%M:%S')}  time to detect {d // 60} min {d % 60:02d} s")
    else:
        missing += 1
        rows.append(f"{name:<45} action {t0}  NOT FIRED YET")
open(sys.argv[3], "w").write("\n".join(rows) + "\n")
print("\n".join(rows))
sys.exit(0 if missing == 0 else 1)
PY
  then
    log "All 10 rules fired"
    RESULT="PASSED"
    break
  fi
  if (( $(date -u +%s) >= deadline )); then
    log "Timeout: some rules did not fire within $((WAIT_AFTER_LAST / 60)) min of the last action"
    RESULT="NOT PASSED"
    break
  fi
  echo "  $(ts) next check in ${POLL_INTERVAL}s"
  sleep "$POLL_INTERVAL"
done

redact < "$EVIDENCE_DIR/02-alerts.raw.json" > "$EVIDENCE_DIR/02-alerts.json"
rm -f "$EVIDENCE_DIR/02-alerts.raw.json"

# ----------------------------------------------------------------------------- 3. seal
phase "3. Result and seal"
log "T6 RESULT: $RESULT"
log "Evidence sealed"
( cd "$EVIDENCE_DIR" && sha256sum [0-9]* timeline.txt > SHA256SUMS )
chmod -R a-w "$EVIDENCE_DIR"
echo "Evidence: $EVIDENCE_DIR"
echo
cat "$EVIDENCE_DIR/03-results.txt"
echo
cat "$EVIDENCE_DIR/timeline.txt"