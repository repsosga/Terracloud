#!/usr/bin/env bash
# Creates the guard set watching the dev alerting configuration (ADR-0013)
# and the deletion locks protecting the Terraform state, the guard set and the dev Key Vault
# (ADR-0011, ADR-0013, purple team finding F7).
set -euo pipefail

: "${ALERT_EMAIL:?Set ALERT_EMAIL before running this script}"

[[ "$ALERT_EMAIL" != *"@exemple."* ]] || { echo "Placeholder address refused"; exit 1; }
echo "Alerts will be sent to: ${ALERT_EMAIL}"

readonly LOCATION="germanywestcentral"
readonly SEC_RG="rg-lp-tc-d-gwc-sec-001"
readonly STATE_RG="rg-lp-tc-state-gwc-001"
readonly DEV_RG="rg-lp-tc-d-gwc-001"
readonly AG_NAME="ag-lp-tc-d-gwc-guard-001"
readonly KV_LOCK_NAME="lock-lp-tc-d-gwc-kv-001"

SUB_ID=$(az account show --query id -o tsv)
DEV_RG_ID="/subscriptions/${SUB_ID}/resourceGroups/${DEV_RG}"

echo "Subscription: $(az account show --query name -o tsv)"
read -r -p "Continue on this subscription? [y/N] " answer
[[ "$answer" == "y" ]] || exit 1

# 1. Resource group (idempotent)
az group create -n "$SEC_RG" -l "$LOCATION" --tags owner=platform environment=dev workload=terracloud data-classification=internal compliance-dora=true compliance-rgpd=false
# 2. Action group


az monitor action-group create -g "$SEC_RG" -n "$AG_NAME" --short-name lptc-guard --action email guard-team "$ALERT_EMAIL" usecommonalertschema

AG_ID=$(az monitor action-group show -g "$SEC_RG" -n "$AG_NAME" --query id -o tsv)

# 3. Guard alerts: created only if missing
create_guard_alert() {
  local name="$1" operation="$2" description="$3"
  if az monitor activity-log alert show -g "$SEC_RG" -n "$name" >/dev/null 2>&1; then
    echo "Alert ${name} already exists, skipped"
    return
  fi
  az monitor activity-log alert create -g "$SEC_RG" -n "$name" --scope "$DEV_RG_ID" --condition category=Administrative and operationName="$operation" and status=Succeeded --action-group "$AG_ID" --description "$description"
}

create_guard_alert "alert-lp-tc-d-gwc-guard-ag-001" \
  "Microsoft.Insights/actionGroups/write" \
  "Guard: action group changed in the dev resource group"
create_guard_alert "alert-lp-tc-d-gwc-guard-alert-001" \
  "Microsoft.Insights/activityLogAlerts/write" \
  "Guard: activity log alert changed in the dev resource group"

# 4. Locks
az group lock create -g "$SEC_RG" -n "lock-lp-tc-d-gwc-sec-001" --lock-type CanNotDelete --notes "Protects the guard alerts (ADR-0013)"
az group lock create -g "$STATE_RG" -n "lock-lp-tc-state-gwc-001" --lock-type CanNotDelete \
  --notes "Protects the Terraform state (ADR-0011)"
KV_ID=$(az keyvault list -g "$DEV_RG" --query "[0].id" -o tsv 2>/dev/null || true)
if [[ -n "$KV_ID" ]]; then
  az lock create --name "$KV_LOCK_NAME" --resource "$KV_ID" --lock-type CanNotDelete \
    --notes "Protects the dev Key Vault from deletion (purple team finding F7)"
else
  echo "No Key Vault in ${DEV_RG} yet: lock ${KV_LOCK_NAME} skipped, re-run this script once the vault exists"
fi
# 5. Final state
az monitor activity-log alert list -g "$SEC_RG" --query "[].{name:name, enabled:enabled}" -o table
az lock list --query "[].{name:name, level:level, scope:id}" -o table