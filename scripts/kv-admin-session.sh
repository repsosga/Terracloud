#!/usr/bin/env bash
# Temporary, IP-restricted administrator session on the private Key Vault (ADR-0009).
#
# Opens the vault's public endpoint to the administrator's current IPv4 address only,
# grants "Key Vault Secrets Officer" just in time, then drops into a time-boxed shell.
# Whatever happens (normal exit, error, Ctrl+C, timeout), the vault is closed again
# and the role assignment is removed.
#
# Usage: scripts/kv-admin-session.sh "<reason, e.g. rotate app-demo-secret>"
#
# Requirements: az (logged in as an administrator), curl.

set -euo pipefail

# --- Configuration -------------------------------------------------------------
KV="kv-tc-d-gwc-001de4d93ee"
RG="rg-lp-tc-d-gwc-001"
ROLE="Key Vault Secrets Officer"
MAX_SESSION_SECONDS="${KV_SESSION_MAX_SECONDS:-1800}"   # shell closed after 30 minutes (override only to test the time box)
PROPAGATION_TIMEOUT=300       # maximum wait for the network rule and the role to apply

REASON="${1:-}"
[[ -n "$REASON" ]] || { echo "Usage: $0 \"<reason>\"" >&2; exit 2; }

log() { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"; }

# --- Pre-flight checks (nothing is changed yet) --------------------------------
log "Pre-flight checks"
az account show -o none
KV_ID=$(az keyvault show --name "$KV" --resource-group "$RG" --query id -o tsv)
ADMIN_ID=$(az ad signed-in-user show --query id -o tsv)
ADMIN_UPN=$(az ad signed-in-user show --query userPrincipalName -o tsv)

MY_IP=$(curl -fsS --max-time 10 https://api.ipify.org)
[[ "$MY_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || { echo "Could not detect a valid public IPv4 address: '$MY_IP'" >&2; exit 1; }

PUBLIC_ACCESS=$(az keyvault show --name "$KV" --query properties.publicNetworkAccess -o tsv)
if [[ "$PUBLIC_ACCESS" != "Disabled" ]]; then
  echo "Public network access is '$PUBLIC_ACCESS', expected 'Disabled'. Investigate before opening a session." >&2
  exit 1
fi

EXISTING=$(az role assignment list --assignee "$ADMIN_ID" --role "$ROLE" --scope "$KV_ID" --query "length(@)" -o tsv)
if [[ "$EXISTING" != "0" ]]; then
  echo "A standing '$ROLE' assignment already exists for $ADMIN_UPN on the vault. Remove it before opening a session." >&2
  exit 1
fi

# --- Closing logic, registered BEFORE anything is opened ------------------------
OPENED=false
ASSIGNMENT_ID=""
CLOSED=false

close_vault() {
  local rc=$?
  $CLOSED && return
  CLOSED=true
  $OPENED || exit "$rc"
  set +e                       # attempt every closing step even if one fails
  local failed=false

  log "Closing: disabling public network access"
  az keyvault update --name "$KV" --resource-group "$RG" \
    --public-network-access Disabled --default-action Deny --bypass None -o none || failed=true

  log "Closing: removing IP rules"
  for rule in $(az keyvault show --name "$KV" --query "properties.networkAcls.ipRules[].value" -o tsv); do
    az keyvault network-rule remove --name "$KV" --resource-group "$RG" --ip-address "$rule" -o none || failed=true
  done

  if [[ -n "$ASSIGNMENT_ID" ]]; then
    log "Closing: removing the just-in-time role assignment"
    az role assignment delete --ids "$ASSIGNMENT_ID" || failed=true
  fi

  local state rules
  state=$(az keyvault show --name "$KV" --query properties.publicNetworkAccess -o tsv)
  rules=$(az keyvault show --name "$KV" --query "length(properties.networkAcls.ipRules)" -o tsv)
  if $failed || [[ "$state" != "Disabled" || "$rules" != "0" ]]; then
    echo "!!! CLOSING INCOMPLETE (publicNetworkAccess=$state, ipRules=$rules). Close the vault manually NOW:" >&2
    echo "    az keyvault update -n $KV -g $RG --public-network-access Disabled --default-action Deny --bypass None" >&2
    echo "    az role assignment list --assignee $ADMIN_ID --scope $KV_ID -o table" >&2
    exit 1
  fi
  log "Vault closed: publicNetworkAccess=Disabled, no IP rule, no just-in-time role"
  exit "$rc"
}
trap close_vault EXIT
trap 'exit 130' INT TERM HUP

# --- Opening -------------------------------------------------------------------
log "Session for $ADMIN_UPN from $MY_IP - reason: $REASON"
OPENED=true

log "Opening the public endpoint, deny by default"
az keyvault update --name "$KV" --resource-group "$RG" \
  --public-network-access Enabled --default-action Deny --bypass None -o none

log "Allowing $MY_IP only"
az keyvault network-rule add --name "$KV" --resource-group "$RG" --ip-address "$MY_IP" -o none

log "Granting '$ROLE' just in time"
ASSIGNMENT_ID=$(az role assignment create \
  --assignee-object-id "$ADMIN_ID" --assignee-principal-type User \
  --role "$ROLE" --scope "$KV_ID" \
  --description "JIT admin session: $REASON" \
  --query id -o tsv)

log "Waiting for the network rule and the role to propagate (up to ${PROPAGATION_TIMEOUT}s)"
deadline=$((SECONDS + PROPAGATION_TIMEOUT))
until az keyvault secret list --vault-name "$KV" -o none 2>/dev/null; do
  (( SECONDS < deadline )) || { echo "Access still denied after ${PROPAGATION_TIMEOUT}s" >&2; exit 1; }
  sleep 15
done

# --- Time-boxed administrator shell --------------------------------------------
log "Access ready. Shell closes automatically after $((MAX_SESSION_SECONDS / 60)) minutes. Type 'exit' when done."
export KV
PS1="[KV-OPEN ${KV}] \w \$ " \
  timeout --foreground --signal=HUP --kill-after=10 "$MAX_SESSION_SECONDS" \
  bash --noprofile --norc -i || true
# An interactive bash ignores SIGTERM (the default signal of timeout): SIGHUP makes it
# exit, and SIGKILL is sent 10 seconds later if it is still running.
log "Administrator shell ended"
# close_vault runs here through the EXIT trap
