#!/usr/bin/env bash
# =============================================================================
# Terraform state backend of TerraCloud: check, or (re)create (L9, gap #1 of the
# dependency map). The backend is the first layer of any rebuild: nothing else
# can be deployed before it exists.
#
# Modes:
#   (no argument)  check only: compares Azure with the expected configuration,
#                  changes nothing, reports missing items and drift.
#   --create       creates the missing items with the expected configuration.
#                  Existing items are never modified: drift is only reported.
#
# Scope: resource group, storage account, blob data protection (versioning and
# soft delete), the two state containers, and the administrator's data access
# to `tfstate` (shared key access is disabled, so the administrator needs a data
# role to run bootstrap/).
# Out of scope: the CI role assignments on the containers (identity procedure,
# gap #3) and the deletion lock (created by bootstrap/guards-alerts.sh, to run
# after this script).
#
# The expected configuration below was measured on the live backend on
# 2026-12-14. Keep the creation flags and the EXPECTED block in sync.
#
# Run manually by an administrator, never from the CI, from the repository root.
# Output: evidence/state-backend-<timestamp>/ (ignored by Git), sealed read-only.
# Exit code: 0 = compliant, 3 = missing items or drift found.
# =============================================================================
set -euo pipefail
shopt -s nullglob

MODE="check"
case "${1:-}" in
  "") ;;
  --create) MODE="create" ;;
  *) echo "Usage: $0 [--create]" >&2; exit 64 ;;
esac

LOCATION="germanywestcentral"
RG="rg-lp-tc-state-gwc-001"
CONTAINERS=(tfstate tfstate-governance)
ADMIN_CONTAINER="tfstate"
TAGS=(owner=platform environment=shared workload=terracloud data-classification=internal compliance-dora=true compliance-rgpd=false)
STORAGE_API="2023-01-01"

ts()  { date -u +%Y-%m-%dT%H:%M:%SZ; }
die() { echo "STOP: $*" >&2; exit 1; }
log() { echo "$(ts) $*" | tee -a "$OUT/timeline.txt"; }

# --- Preconditions -------------------------------------------------------------
[[ "$(git rev-parse --show-toplevel 2>/dev/null)" == "$PWD" ]] || die "Run this script from the repository root."
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."

SUB_ID="$(az account show --query id -o tsv)"
SUB_NAME="$(az account show --query name -o tsv)"
SA="lptcstategwc001${SUB_ID: -6}"   # naming rule: last 6 characters of the subscription ID

echo "Mode:            $MODE"
echo "Subscription:    $SUB_NAME"
echo "Resource group:  $RG ($LOCATION)"
echo "Storage account: $SA"
read -r -p "Continue? [y/N] " answer
[[ "$answer" == "y" ]] || die "Cancelled."

OUT="evidence/state-backend-$(date -u +%Y%m%dT%H%M%SZ)"
[[ ! -e "$OUT" ]] || die "$OUT already exists: wait one second and run again."
mkdir -p "$OUT"
MISSING=()
log "Started, mode $MODE"

# --- 1. Resource group -----------------------------------------------------------
RG_EXISTS=false
if [[ "$(az group exists -n "$RG")" == "true" ]]; then
  RG_EXISTS=true; log "Resource group exists"
elif [[ "$MODE" == "create" ]]; then
  az group create -n "$RG" -l "$LOCATION" --tags "${TAGS[@]}" -o none
  RG_EXISTS=true; log "Resource group created"
else
  MISSING+=("resource group $RG"); log "MISSING: resource group $RG"
fi

# --- 2. Storage account and blob data protection ---------------------------------
SA_EXISTS=false
if $RG_EXISTS && az storage account show -g "$RG" -n "$SA" -o none 2>/dev/null; then
  SA_EXISTS=true; log "Storage account exists"
elif [[ "$MODE" == "create" ]]; then
  [[ "$(az storage account check-name -n "$SA" --query nameAvailable -o tsv)" == "true" ]] \
    || die "Name $SA is not available (taken elsewhere, or still held after a recent deletion)."
  az storage account create -g "$RG" -n "$SA" -l "$LOCATION" \
    --sku Standard_ZRS --kind StorageV2 --access-tier Hot \
    --min-tls-version TLS1_2 --https-only true \
    --allow-blob-public-access false --allow-shared-key-access false \
    --allow-cross-tenant-replication false \
    --public-network-access Enabled --default-action Allow --bypass AzureServices \
    --require-infrastructure-encryption false \
    --tags "${TAGS[@]}" -o none
  SA_ID="$(az storage account show -g "$RG" -n "$SA" --query id -o tsv)"
  # No Azure CLI flag for this property: set through the ARM API (StorageAccountUpdateParameters).
  az rest --method patch --url "https://management.azure.com${SA_ID}?api-version=${STORAGE_API}" \
    --body '{"properties":{"defaultToOAuthAuthentication":true}}' -o none
  az storage account blob-service-properties update -g "$RG" -n "$SA" \
    --enable-versioning true \
    --enable-delete-retention true --delete-retention-days 7 \
    --enable-container-delete-retention true --container-delete-retention-days 7 -o none
  SA_EXISTS=true; log "Storage account created, with blob versioning and soft delete (7 days)"
else
  MISSING+=("storage account $SA"); log "MISSING: storage account $SA"
fi

# --- 3. State containers ---------------------------------------------------------
ADMIN_CONTAINER_EXISTS=false
if $SA_EXISTS; then
  SA_ID="$(az storage account show -g "$RG" -n "$SA" --query id -o tsv)"
  for c in "${CONTAINERS[@]}"; do
    if az storage container-rm show -g "$RG" --storage-account "$SA" -n "$c" -o none 2>/dev/null; then
      log "Container $c exists"
    elif [[ "$MODE" == "create" ]]; then
      az storage container-rm create -g "$RG" --storage-account "$SA" -n "$c" --public-access off -o none
      log "Container $c created"
    else
      MISSING+=("container $c"); log "MISSING: container $c"; continue
    fi
    if [[ "$c" == "$ADMIN_CONTAINER" ]]; then ADMIN_CONTAINER_EXISTS=true; fi
  done
fi

# --- 4. Administrator data access to the bootstrap state -------------------------
if $ADMIN_CONTAINER_EXISTS; then
  ADMIN_OID="$(az ad signed-in-user show --query id -o tsv)"
  SCOPE="$SA_ID/blobServices/default/containers/$ADMIN_CONTAINER"
  count="$(az role assignment list --assignee "$ADMIN_OID" --scope "$SCOPE" \
             --role "Storage Blob Data Contributor" --query 'length(@)' -o tsv)"
  if [[ "$count" -ge 1 ]]; then
    log "Administrator data access to $ADMIN_CONTAINER exists"
  elif [[ "$MODE" == "create" ]]; then
    az role assignment create --assignee-object-id "$ADMIN_OID" --assignee-principal-type User \
      --role "Storage Blob Data Contributor" --scope "$SCOPE" -o none
    log "Administrator data access to $ADMIN_CONTAINER created (allow a few minutes for propagation)"
  else
    MISSING+=("administrator data access to $ADMIN_CONTAINER"); log "MISSING: administrator data access to $ADMIN_CONTAINER"
  fi
fi

# --- 5. Drift check against the expected configuration ---------------------------
if $RG_EXISTS; then
  az group show -n "$RG" --query "{location:location, tags:tags}" -o json > "$OUT/actual-resource-group.json"
fi
if $SA_EXISTS; then
  az storage account show -g "$RG" -n "$SA" --query "{sku:sku.name, kind:kind, accessTier:accessTier, minTls:minimumTlsVersion, httpsOnly:enableHttpsTrafficOnly, sharedKey:allowSharedKeyAccess, oauthDefault:defaultToOAuthAuthentication, blobPublic:allowBlobPublicAccess, crossTenant:allowCrossTenantReplication, publicNetwork:publicNetworkAccess, netDefault:networkRuleSet.defaultAction, bypass:networkRuleSet.bypass, ipRules:length(networkRuleSet.ipRules), infraEnc:encryption.requireInfrastructureEncryption, tags:tags}" -o json > "$OUT/actual-storage-account.json"
  az storage account blob-service-properties show -g "$RG" -n "$SA" --query "{versioning:isVersioningEnabled, blobSoftDelete:deleteRetentionPolicy, containerSoftDelete:containerDeleteRetentionPolicy, changeFeed:changeFeed.enabled, restore:restorePolicy.enabled}" -o json > "$OUT/actual-blob-service.json"
  az storage container-rm list -g "$RG" --storage-account "$SA" --query "[].{name:name, publicAccess:publicAccess}" -o json > "$OUT/actual-containers.json"
fi

python3 - "$OUT" "${CONTAINERS[*]}" "${TAGS[@]}" > "$OUT/drift.txt" <<'PY'
import json, os, sys
out, containers, tags = sys.argv[1], sys.argv[2].split(), dict(t.split("=", 1) for t in sys.argv[3:])

EXPECTED = {
    "resource-group": {"location": "germanywestcentral", "tags": tags},
    "storage-account": {
        "sku": "Standard_ZRS", "kind": "StorageV2", "accessTier": "Hot", "minTls": "TLS1_2",
        "httpsOnly": True, "sharedKey": False, "oauthDefault": True, "blobPublic": False,
        "crossTenant": False, "publicNetwork": "Enabled", "netDefault": "Allow",
        "bypass": "AzureServices", "ipRules": 0, "infraEnc": False, "tags": tags,
    },
    "blob-service": {
        "versioning": True,
        "blobSoftDelete.enabled": True, "blobSoftDelete.days": 7, "blobSoftDelete.allowPermanentDelete": False,
        "containerSoftDelete.enabled": True, "containerSoftDelete.days": 7,
        "changeFeed": False, "restore": False,
    },
}

def get(d, path):
    for key in path.split("."):
        d = d.get(key) if isinstance(d, dict) else None
    return d

drift = []
for name, expected in EXPECTED.items():
    path = f"{out}/actual-{name}.json"
    if not os.path.exists(path):
        continue  # missing item, already reported
    actual = json.load(open(path))
    for key, value in expected.items():
        found = get(actual, key)
        if key in ("changeFeed", "restore"):
            found = bool(found)  # null means disabled
        if found != value:
            drift.append(f"{name}: {key} expected {value!r}, found {found!r}")

path = f"{out}/actual-containers.json"
if os.path.exists(path):
    found = {c["name"]: c["publicAccess"] for c in json.load(open(path))}
    for name, access in found.items():
        if name not in containers:
            drift.append(f"containers: unexpected container {name}")
        elif access not in (None, "None"):
            drift.append(f"containers: {name} public access is {access}")

print("\n".join(drift) if drift else "No drift")
PY

cat "$OUT/drift.txt"
DRIFT="$(grep -vc '^No drift$' "$OUT/drift.txt" || true)"
log "Result: ${#MISSING[@]} missing item(s), $DRIFT drift(s)"

( cd "$OUT" && sha256sum -- *.json *.txt > SHA256SUMS )
chmod -R a-w "$OUT"
echo
echo "Evidence sealed in $OUT"

if (( ${#MISSING[@]} > 0 || DRIFT > 0 )); then
  exit 3
fi