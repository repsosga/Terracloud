#!/usr/bin/env bash
# Applies the security alert rules of bootstrap/security-alerts.tf from an up-to-date main (plan checked: alert rules only, at most 10), verifies them in Azure and seals the evidence; --plan-only stops after the plan.
set -euo pipefail

readonly SEC_RG="rg-lp-tc-d-gwc-sec-001"
readonly GUARD_AG="ag-lp-tc-d-gwc-guard-001"
readonly EXPECTED_COUNT=10
readonly PLAN_FILE="/tmp/security-alerts.tfplan"

MODE="apply"
case "${1:-}" in
  "") ;;
  --plan-only) MODE="plan" ;;
  *) echo "Usage: $0 [--plan-only]" >&2; exit 2 ;;
esac

EVIDENCE_DIR=""
ts()    { date -u +%Y-%m-%dT%H:%M:%SZ; }
phase() { echo; echo "===== $* ====="; }
pause() { echo; read -r -p ">>> $1 Press Enter to continue, Ctrl+C to stop. " _; }
log()   { local l; l="$(ts) $*"; echo "$l"; if [[ -n $EVIDENCE_DIR ]]; then echo "$l" >> "$EVIDENCE_DIR/timeline.txt"; fi; return 0; }
die()   { echo; echo "STOP: $*" >&2; if [[ -n $EVIDENCE_DIR ]]; then echo "$(ts) STOP: $*" >> "$EVIDENCE_DIR/timeline.txt"; fi; exit 1; }
trap 'rm -f "$PLAN_FILE"' EXIT

# ----------------------------------------------------------------------------- 0. checks
phase "0. Checks (read-only)"
[[ "$(git rev-parse --show-toplevel)" == "$PWD" ]] || die "Run this script from the repository root."
[[ -f bootstrap/security-alerts.tf ]] || die "bootstrap/security-alerts.tf is missing."
[[ -f bootstrap/ci.auto.tfvars ]] || die "bootstrap/ci.auto.tfvars is missing (bootstrap variables)."
if env | grep -q '^ARM_'; then die "ARM_* variables are set: Terraform would not use your Azure CLI account."; fi
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."
if [[ $MODE == "apply" ]]; then
  git fetch -q origin
  [[ "$(git branch --show-current)" == "main" ]] || die "Apply from main only (use --plan-only on a branch)."
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || die "main is not up to date: git pull --ff-only"
  [[ -z "$(git status --porcelain -- bootstrap/)" ]] || die "bootstrap/ has uncommitted changes: apply only reviewed code."
  EVIDENCE_DIR="evidence/alerts-apply-$(date -u +%Y%m%dT%H%M%SZ)"
  [[ ! -e $EVIDENCE_DIR ]] || die "$EVIDENCE_DIR already exists."
  mkdir -p "$EVIDENCE_DIR"
  log "Checks OK: main at $(git rev-parse --short HEAD) = origin/main"
fi

# The subscription has an allowed-locations policy; Activity Log alerts are "global".
if ! grep -rqi '"global"' governance/policies/; then
  echo "WARNING: no \"global\" exception found in governance/policies/: the allowed-locations policy"
  echo "         might deny the alerts at apply time (the plan cannot show it)."
fi

terraform fmt -check -diff bootstrap || die "bootstrap/ is not formatted: terraform fmt bootstrap"
terraform -chdir=bootstrap validate -no-color

# ----------------------------------------------------------------------------- 1. plan
phase "1. Plan"
rc=0
terraform -chdir=bootstrap plan -input=false -no-color -out="$PLAN_FILE" -detailed-exitcode || rc=$?
[[ $rc -eq 2 ]] || die "Plan exit code $rc (expected 2: changes to apply; 0 means nothing left to create)."

summary="$(terraform -chdir=bootstrap show -json "$PLAN_FILE" | python3 -c '
import json, sys
mandatory = {"owner", "environment", "workload", "data-classification", "compliance-dora", "compliance-rgpd"}
plan = json.load(sys.stdin)
changes = [c for c in plan.get("resource_changes", []) if c["change"]["actions"] not in (["no-op"], ["read"])]
bad, names = [], []
for c in changes:
    ok = (c["type"] == "azurerm_monitor_activity_log_alert"
          and c["address"].startswith("azurerm_monitor_activity_log_alert.security[")
          and c["change"]["actions"] == ["create"])
    if not ok:
        bad.append(c["address"] + " " + "/".join(c["change"]["actions"]))
        continue
    after = c["change"]["after"]
    missing = mandatory - set((after.get("tags") or {}).keys())
    if missing:
        bad.append(c["address"] + " missing tags: " + ", ".join(sorted(missing)))
    names.append(after["name"])
for n in sorted(names):
    print("CREATE " + n)
for b in bad:
    print("UNEXPECTED " + b)
')"
echo "$summary"
if [[ -n $EVIDENCE_DIR ]]; then echo "$summary" > "$EVIDENCE_DIR/01-plan-summary.txt"; fi
if grep -q '^UNEXPECTED' <<< "$summary"; then die "The plan contains unexpected changes (see UNEXPECTED lines)."; fi
count="$(grep -c '^CREATE' <<< "$summary" || true)"
(( count >= 1 && count <= EXPECTED_COUNT )) || die "The plan creates $count alert rules, between 1 and $EXPECTED_COUNT expected."
log "Plan OK: $count alert rule(s) to create, nothing else, ADR-0004 tags present"

if [[ $MODE == "plan" ]]; then
  phase "Done (plan only)"
  echo "Nothing was applied. Apply from main after the merge: $0"
  exit 0
fi

# ----------------------------------------------------------------------------- 2. apply
phase "2. Apply"
pause "The saved plan above will be applied (creates only)."
terraform -chdir=bootstrap apply -input=false -no-color "$PLAN_FILE"
log "Apply done"

# ----------------------------------------------------------------------------- 3. verify
phase "3. Verify in Azure"
az monitor activity-log alert list -g "$SEC_RG" \
  --query "[?!contains(name, 'guard')].{name:name, enabled:enabled, scopes:length(scopes), actionGroup:actions.actionGroups[0].actionGroupId}" -o json \
  | sed -E 's#/subscriptions/[0-9a-fA-F-]{36}#/subscriptions/<SUB>#Ig' > "$EVIDENCE_DIR/02-alerts-after.json"
python3 - "$EVIDENCE_DIR/02-alerts-after.json" "$GUARD_AG" "$EXPECTED_COUNT" <<'PY'
import json, sys
alerts = json.load(open(sys.argv[1]))
guard, expected = sys.argv[2].lower(), int(sys.argv[3])
problems = [a["name"] for a in alerts
            if not a["enabled"] or not (a["actionGroup"] or "").lower().endswith("/" + guard)]
print(f"{len(alerts)} security alert rules found in the security resource group")
if len(alerts) != expected or problems:
    sys.exit(f"Verification failed: expected {expected} enabled rules notifying {guard}; problems: {problems}")
PY
log "Verified: $EXPECTED_COUNT rules enabled in $SEC_RG, all notifying $GUARD_AG"

# ----------------------------------------------------------------------------- 4. seal
phase "4. Seal the evidence"
log "Evidence sealed"
( cd "$EVIDENCE_DIR" && sha256sum [0-9]* timeline.txt > SHA256SUMS )
chmod -R a-w "$EVIDENCE_DIR"
echo "Evidence: $EVIDENCE_DIR"
echo
cat "$EVIDENCE_DIR/timeline.txt"