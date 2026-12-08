#!/usr/bin/env bash
# cleanup-teardown.sh — finishes the L8 twin teardown that `az ad app delete` left incomplete:
#   1. deletes the twin's ORPHANED role assignments (vault one via a lock lift/re-add),
#   2. purges the soft-deleted twin app + SP from the Entra recycle bin (hard-delete),
#   3. shreds local plaintext state copies.
#
# MAKES CHANGES. Dry-run by default; set APPLY=1 to execute.
# Safety: refuses the real CI, acts only on orphaned twin assignments and recycle-bin
# items named exactly like the twin, and re-adds the vault lock on exit if interrupted.
#
#   EXPECTED_SUB=<sub-id> CI_OBJECT_ID=<real CI SP object id> ./cleanup-teardown.sh         # preview
#   EXPECTED_SUB=<sub-id> CI_OBJECT_ID=<real CI SP object id> APPLY=1 ./cleanup-teardown.sh # execute

set -uo pipefail

: "${EXPECTED_SUB:?set EXPECTED_SUB}"
: "${CI_OBJECT_ID:?set CI_OBJECT_ID to the real CI SP OBJECT id}"
APPLY="${APPLY:-0}"
TWIN_DIR="${TWIN_DIR:-$HOME/projects/l8-twin}"
TWIN_ENV="${TWIN_ENV:-$TWIN_DIR/twin-ids.env}"
VAULT_NAME="${VAULT_NAME:-kv-tc-d-gwc-001de4d93ee}"
VAULT_RG="${VAULT_RG:-rg-lp-tc-d-gwc-001}"
LOCK_NAME="${LOCK_NAME:-lock-lp-tc-d-gwc-kv-001}"
TWIN_DISPLAY="${TWIN_DISPLAY:-app-lp-tc-l8-twin}"

TS="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="$HOME/projects/l8-evidence/post-teardown"; mkdir -p "$OUT"
LOG="$OUT/cleanup-$TS.log"
log() { printf '%s\n' "$*" | tee -a "$LOG"; }
run() { if [ "$APPLY" = 1 ]; then log "    RUN> $*"; "$@" 2>&1 | tee -a "$LOG"; else log "    DRY> $*"; fi; }

CI="$(printf '%s' "$CI_OBJECT_ID" | tr 'A-Z' 'a-z')"
VAULT_ORPH=()
LOCK_REINSTATE=""

reinstate_lock() {
  [ -n "$LOCK_REINSTATE" ] || return 0
  log "  [trap] re-adding vault lock before exit"
  az lock create --name "$LOCK_NAME" --lock-type CanNotDelete \
    --resource-group "$VAULT_RG" --resource-name "$VAULT_NAME" \
    --resource-type Microsoft.KeyVault/vaults >/dev/null 2>&1 || true
}
trap reinstate_lock EXIT

# ---- preflight ----
log "cleanup-teardown $TS — mode: $([ "$APPLY" = 1 ] && echo APPLY || echo DRY-RUN)"
CUR_SUB="$(az account show --query id -o tsv)" || { log "FATAL: az not logged in"; exit 2; }
[ "$(printf '%s' "$CUR_SUB" | tr 'A-Z' 'a-z')" = "$(printf '%s' "$EXPECTED_SUB" | tr 'A-Z' 'a-z')" ] \
  || { log "FATAL: wrong subscription ($CUR_SUB)"; exit 2; }
[ -f "$TWIN_ENV" ] || { log "FATAL: $TWIN_ENV not found"; exit 2; }
# shellcheck disable=SC1090
source "$TWIN_ENV"                       # TWIN_APP_ID, TWIN_SP_OBJ
TWIN_SP="$(printf '%s' "${TWIN_SP_OBJ:-}" | tr 'A-Z' 'a-z')"
[ -n "$TWIN_SP" ]     || { log "FATAL: TWIN_SP_OBJ empty"; exit 2; }
[ "$TWIN_SP" != "$CI" ] || { log "FATAL: twin == CI — refusing"; exit 2; }
if az ad sp show --id "$TWIN_SP" >/dev/null 2>&1; then
  log "FATAL: twin SP is still LIVE — purge it first (won't strip a live principal)"; exit 2
fi
VAULT_ID="$(az keyvault show -n "$VAULT_NAME" --query id -o tsv)" || { log "FATAL: vault not found"; exit 2; }
log "subscription OK — twin SP ${TWIN_SP:0:8}… is gone (assignments orphaned)"

# ---- 1. orphaned role assignments of the twin ----
log ""; log "== 1. Orphaned role assignments of the twin =="
ASSIGN="$(az role assignment list --all -o json)"
mapfile -t ORPH < <(jq -r --arg p "$TWIN_SP" --arg ci "$CI" '
  .[] | select((.principalId|ascii_downcase)==$p)
      | select((.principalId|ascii_downcase)!=$ci)
      | select((.principalName // "")=="")
      | .id' <<<"$ASSIGN")
log "  ${#ORPH[@]} orphaned assignment(s) found"
for aid in "${ORPH[@]}"; do
  if [[ "$aid" == *"/Microsoft.KeyVault/vaults/$VAULT_NAME/"* ]]; then
    VAULT_ORPH+=("$aid")
  else
    log "  delete …${aid: -40}"; run az role assignment delete --ids "$aid"
  fi
done

# ---- 1b. vault-scoped orphan(s): behind the CanNotDelete lock ----
if [ "${#VAULT_ORPH[@]}" -gt 0 ]; then
  log ""; log "== 1b. Vault-scoped orphan(s) (lift lock → delete → re-add lock) =="
  LOCK_ID="$(az lock list --resource "$VAULT_ID" --query "[0].id" -o tsv)"
  if [ -n "$LOCK_ID" ]; then
    log "  lifting lock …${LOCK_ID: -24}"; run az lock delete --ids "$LOCK_ID"
    [ "$APPLY" = 1 ] && LOCK_REINSTATE=1
  fi
  for aid in "${VAULT_ORPH[@]}"; do
    log "  delete …${aid: -40}"; run az role assignment delete --ids "$aid"
  done
  log "  re-adding lock $LOCK_NAME"
  run az lock create --name "$LOCK_NAME" --lock-type CanNotDelete \
      --resource-group "$VAULT_RG" --resource-name "$VAULT_NAME" --resource-type Microsoft.KeyVault/vaults
  LOCK_REINSTATE=""
fi

# ---- 2. purge the soft-deleted twin from the Entra recycle bin ----
log ""; log "== 2. Purge soft-deleted twin (recycle bin) =="
for kind in application servicePrincipal; do
  url="https://graph.microsoft.com/v1.0/directory/deletedItems/microsoft.graph.${kind}?\$select=id,displayName"
  ids="$(az rest --method get --url "$url" -o json 2>>"$LOG" \
        | jq -r --arg n "$TWIN_DISPLAY" '.value[] | select(.displayName==$n) | .id')"
  if [ -z "$ids" ]; then log "  no soft-deleted $kind named $TWIN_DISPLAY"; continue; fi
  while read -r id; do
    [ -n "$id" ] || continue
    log "  purge $kind ${id:0:8}…"
    run az rest --method delete --url "https://graph.microsoft.com/v1.0/directory/deletedItems/$id"
  done <<<"$ids"
done

# ---- 3. local hygiene: shred plaintext state copies ----
log ""; log "== 3. Local state copies =="
mapfile -t STATES < <(find "$TWIN_DIR" -maxdepth 1 -type f -name '*state*.json' 2>/dev/null)
log "  ${#STATES[@]} state copy/copies in $TWIN_DIR"
for f in "${STATES[@]}"; do log "  shred $(basename "$f")"; run shred -u "$f"; done

log ""
if [ "$APPLY" = 1 ]; then log "DONE — re-run verify-teardown.sh, target FAIL: 0."
else log "DRY-RUN done — re-run with APPLY=1 to execute."; fi
log "log: $LOG"
