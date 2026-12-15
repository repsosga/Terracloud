#!/usr/bin/env bash
# =============================================================================
# One-off fix (L9 export, 2026-12-15): remove the temporary "Key Vault Secrets
# User" role left on the vault by scripts/l9/export.sh. Its revocation failed
# with ScopeLocked: the vault carries its own CanNotDelete lock.
#
# Steps, with a trap that recreates the lock whatever happens:
#   1. read the vault lock(s): name, level, notes;
#   2. delete the lock(s), delete the leftover role assignment, recreate the
#      lock(s) with the same name, level and notes;
#   3. verify: no vault data role left for the administrator, lock(s) back.
# Usage (from the repository root): scripts/l9/remove-vault-break-glass-role.sh
# Output: evidence/l9-vault-role-removal-<timestamp>/, sealed read-only.
# =============================================================================
set -euo pipefail

DEV_RG="rg-lp-tc-d-gwc-001"
ROLE="Key Vault Secrets User"

ts()  { date -u +%Y-%m-%dT%H:%M:%SZ; }
die() { echo "STOP: $*" >&2; exit 1; }
log() { echo "$(ts) $*" | tee -a "$OUT/timeline.txt"; }

[[ "$(git rev-parse --show-toplevel 2>/dev/null)" == "$PWD" ]] || die "Run this script from the repository root."
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."

KV="$(az keyvault list -g "$DEV_RG" --query '[0].name' -o tsv)"
KV_ID="$(az keyvault show -n "$KV" --query id -o tsv)"
ME="$(az ad signed-in-user show --query id -o tsv)"
mapfile -t ASSIGNMENTS < <(az role assignment list --assignee "$ME" --scope "$KV_ID" --role "$ROLE" --query "[].id" -o tsv)
(( ${#ASSIGNMENTS[@]} > 0 )) || { echo "No '$ROLE' assignment for the administrator on $KV: nothing to do."; exit 0; }
LOCKS="$(az lock list -g "$DEV_RG" -o json | jq --arg kv "/vaults/$KV/" '[.[] | select(.id | ascii_downcase | contains($kv | ascii_downcase)) | {id, name, level, notes}]')"
(( $(jq length <<<"$LOCKS") > 0 )) || die "No lock found on $KV, yet the revocation failed with ScopeLocked: investigate."

echo "Vault: $KV"
echo "Leftover assignment(s) to remove: ${#ASSIGNMENTS[@]}"
echo "Lock(s) to lift and recreate identically:"; jq -r '.[] | "  \(.name)  \(.level)  \(.notes // "")"' <<<"$LOCKS"
read -rp "Continue? [y/N] " answer
[[ "$answer" == "y" ]] || die "Cancelled."

OUT="evidence/l9-vault-role-removal-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT"
jq . <<<"$LOCKS" | sed -E 's#/subscriptions/[0-9a-fA-F-]{36}#/subscriptions/<SUB>#g' > "$OUT/locks-before.json"
log "Started: ${#ASSIGNMENTS[@]} assignment(s) to remove"

LIFTED=""
recreate_locks() {
  [[ -n "$LIFTED" ]] || return 0
  while read -r lock; do
    name="$(jq -r .name <<<"$lock")"; level="$(jq -r .level <<<"$lock")"; notes="$(jq -r '.notes // ""' <<<"$lock")"
    if az lock create --name "$name" --lock-type "$level" --resource "$KV_ID" --notes "$notes" -o none; then
      log "Lock $name ($level) recreated"
    else
      log "ALERT lock $name could not be recreated: recreate it by hand now"
    fi
  done < <(jq -c '.[]' <<<"$LOCKS")
  LIFTED=""
}
finish() {
  local rc=$?
  set +e
  recreate_locks
  after="$(az lock list -g "$DEV_RG" -o json | jq --arg kv "/vaults/$KV/" '[.[] | select(.id | ascii_downcase | contains($kv | ascii_downcase)) | {name, level, notes}] | sort_by(.name)')"
  before="$(jq '[.[] | {name, level, notes}] | sort_by(.name)' <<<"$LOCKS")"
  if [[ "$after" == "$before" ]]; then log "OK lock(s) identical to before"; else log "ALERT lock(s) differ from before"; rc=2; fi
  left="$(az role assignment list --assignee "$ME" --scope "$KV_ID" --role "$ROLE" --query 'length(@)' -o tsv)"
  if [[ "$left" == "0" ]]; then log "OK no '$ROLE' left for the administrator on the vault"; else log "ALERT $left assignment(s) still present"; rc=2; fi
  ( cd "$OUT" && sha256sum -- * > SHA256SUMS ); chmod -R a-w "$OUT"
  echo; echo "Evidence sealed in $OUT"
  exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT TERM

start=$SECONDS
while read -r lock_id; do
  LIFTED=1
  az lock delete --ids "$lock_id"
  log "Lock lifted: ${lock_id##*/}"
done < <(jq -r '.[].id' <<<"$LOCKS")
for id in "${ASSIGNMENTS[@]}"; do
  az role assignment delete --ids "$id"
  log "Assignment removed: ${id##*/}"
done
recreate_locks
log "Lock window: $(( SECONDS - start )) s"