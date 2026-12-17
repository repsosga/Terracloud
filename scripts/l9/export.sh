#!/usr/bin/env bash
# =============================================================================
# L9 MUST 3 — real export of the TerraCloud data and secrets, verified.
#
# Exports, then proves each export complete:
#   1. the application images (every tag of terracloud-api, every platform and
#      attestation), copied with skopeo into an OCI image layout; verified:
#      digests equal the registry's, and every blob referenced by every index
#      and manifest is present with the right SHA-256 (restorable without the
#      registry);
#   2. the state of the three Terraform roots; verified: valid Terraform state
#      JSON, and Content-MD5 equal to the blob's when the blob carries one;
#   3. the Log Analytics tables over a fixed 30-day window, JSON; verified: row
#      count equal to a count query over the same window;
#   4. every Key Vault secret (value), through a break-glass access.
# States, logs and secrets are packed into one archive encrypted with a
# passphrase (GPG, AES-256): they hold sensitive values and personal data.
# The archive is decrypted again and checked against its manifest.
#
# Break-glass accesses, all removed by a trap on exit, success or failure:
#   - Key Vault: temporary "Key Vault Secrets User" role at the scope of the dev
#     resource group (the vault carries its own CanNotDelete lock, which would
#     block the revocation of a role assigned on the vault itself), public
#     network access enabled for this workstation's IP only; closed as soon as
#     the secrets are read, then the vault configuration is compared with the
#     one captured before (Terraform must see no drift);
#   - governance state: temporary "Storage Blob Data Reader" at subscription
#     scope. Not at container scope: the state resource group is locked
#     (CanNotDelete), which would block the revocation.
# These changes are expected to trigger the security alerts (rbac-write,
# rbac-delete, vault alerts): note the times printed below.
#
# Usage (from the repository root; needs skopeo: sudo apt install skopeo):
#   scripts/l9/export.sh
# Output: evidence/l9-export-<timestamp>/ (ignored by Git), sealed read-only.
# =============================================================================
set -euo pipefail
umask 077

DEV_RG="rg-lp-tc-d-gwc-001"
WORKSPACE="log-lp-tc-d-gwc-001"
IMAGE_REPO="terracloud-api"
TABLES=(AppRequests AppDependencies AppTraces AppMetrics AppPerformanceCounters AppAvailabilityResults AZKVAuditLogs Usage)
STATES=("tfstate|bootstrap/terraform.tfstate" "tfstate|environments/dev/terraform.tfstate" "tfstate-governance|environments/policies/terraform.tfstate")
PROPAGATION_LIMIT=600   # seconds to wait for a new role or network rule to take effect

ts()  { date -u +%Y-%m-%dT%H:%M:%SZ; }
die() { echo "STOP: $*" >&2; exit 1; }
log() { echo "$(ts) $*" | tee -a "$OUT/timeline.txt"; }

# Run a command until it succeeds or the limit (seconds) is reached; print its output.
retry() {
  local limit=$1 start=$SECONDS out; shift
  until out=$("$@" 2>/dev/null); do
    (( SECONDS - start < limit )) || return 1
    sleep 15
  done
  printf '%s' "$out"
}

# --- Preconditions -----------------------------------------------------------------
[[ "$(git rev-parse --show-toplevel 2>/dev/null)" == "$PWD" ]] || die "Run this script from the repository root."
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."
for tool in skopeo gpg jq curl shred tar openssl python3; do command -v "$tool" >/dev/null || die "$tool is missing."; done

SUB="$(az account show --query id -o tsv)"
ME="$(az ad signed-in-user show --query id -o tsv)"
[[ "$(az role assignment list --assignee "$ME" --scope "/subscriptions/$SUB" --role Owner --query 'length(@)' -o tsv)" -ge 1 ]] \
  || die "The signed-in user is not Owner of the subscription: it cannot grant itself the temporary roles."
SA="lptcstategwc001${SUB: -6}"
ACR="$(az acr list -g "$DEV_RG" --query '[0].name' -o tsv)"
KV="$(az keyvault list -g "$DEV_RG" --query '[0].name' -o tsv)"
WS_ID="$(az monitor log-analytics workspace show -g "$DEV_RG" -n "$WORKSPACE" --query customerId -o tsv)"
[[ -n "$ACR" && -n "$KV" && -n "$WS_ID" ]] || die "Registry, vault or workspace not found in $DEV_RG."
DEV_RG_SCOPE="/subscriptions/$SUB/resourceGroups/$DEV_RG"
# The temporary roles are assigned above the locked scopes; check that those scopes are not locked themselves.
LOCK_IDS="$(az lock list --query "[].id" -o tsv)"
if grep -Eiq "^/subscriptions/$SUB/providers/Microsoft.Authorization/locks/" <<<"$LOCK_IDS"; then
  die "A lock exists at subscription scope: the temporary state reader could not be revoked."
fi
if grep -Eiq "^$DEV_RG_SCOPE/providers/Microsoft.Authorization/locks/" <<<"$LOCK_IDS"; then
  die "A lock exists on $DEV_RG itself: the temporary vault role could not be revoked."
fi
VAULT_QUERY="{public:properties.publicNetworkAccess, acl:properties.networkAcls}"
VAULT_BEFORE="$(az keyvault show -n "$KV" --query "$VAULT_QUERY" -o json)"
[[ "$(jq -r .public <<<"$VAULT_BEFORE")" == "Disabled" ]] || die "The vault is not closed (public network access is not Disabled): investigate first."
MYIP="$(curl -fsS https://api.ipify.org)"
[[ "$MYIP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "Could not determine this workstation's public IPv4 address."

echo "Registry: $ACR   Vault: $KV   State account: $SA   Workstation IP: $MYIP"
echo "The vault will be opened to this IP only, for the time needed to read its secrets."
read -rsp "Passphrase for the encrypted archive (12 characters minimum): " PASS; echo
[[ ${#PASS} -ge 12 ]] || die "Passphrase too short."
read -rsp "Passphrase again: " PASS2; echo
[[ "$PASS" == "$PASS2" ]] || die "Passphrases differ."
unset PASS2
read -rp "Continue? [y/N] " answer
[[ "$answer" == "y" ]] || die "Cancelled."

OUT="evidence/l9-export-$(date -u +%Y%m%dT%H%M%SZ)"
[[ ! -e "$OUT" ]] || die "$OUT already exists: wait one second and run again."
mkdir -p "$OUT"
WORK="$(mktemp -d)"; VERIFY="$(mktemp -d)"
mkdir -p "$WORK/states" "$WORK/logs" "$WORK/secrets"
jq . <<<"$VAULT_BEFORE" > "$OUT/vault-network-before.json"
log "Started"

# --- Break-glass helpers and cleanup -----------------------------------------------
KV_ROLE_ID=""; KV_OPENED=""; KV_RULE=""; SUB_ROLE_ID=""; KV_TOUCHED=""; SEALED=""

# A failed revocation is logged and checked again at exit; it never aborts an export already read.
close_vault() {
  if [[ -n "$KV_OPENED" ]]; then
    if az keyvault update -n "$KV" --public-network-access Disabled -o none; then KV_OPENED=""; log "BREAK-GLASS vault public access disabled"
    else log "ALERT vault public access could not be disabled"; fi
  fi
  if [[ -n "$KV_RULE" ]]; then
    if az keyvault network-rule remove -n "$KV" --ip-address "$MYIP/32" -o none; then KV_RULE=""; log "BREAK-GLASS vault IP rule removed"
    else log "ALERT vault IP rule could not be removed"; fi
  fi
  if [[ -n "$KV_ROLE_ID" ]]; then
    if az role assignment delete --ids "$KV_ROLE_ID"; then KV_ROLE_ID=""; log "BREAK-GLASS temporary vault role removed"
    else log "ALERT temporary vault role could not be removed"; fi
  fi
  return 0
}

revoke_sub_reader() {
  if [[ -n "$SUB_ROLE_ID" ]]; then
    if az role assignment delete --ids "$SUB_ROLE_ID"; then SUB_ROLE_ID=""; log "BREAK-GLASS temporary subscription data reader removed"
    else log "ALERT temporary subscription data reader could not be removed"; fi
  fi
  return 0
}

seal() {
  [[ -z "$SEALED" ]] || return 0
  ( cd "$OUT" && sha256sum -- * > SHA256SUMS )
  chmod -R a-w "$OUT"
  SEALED=1
}

cleanup() {
  local rc=$?
  set +e
  close_vault
  revoke_sub_reader
  skopeo logout "$ACR.azurecr.io" >/dev/null 2>&1
  find "$WORK" "$VERIFY" -type f -exec shred -u {} + 2>/dev/null
  rm -rf "$WORK" "$VERIFY"
  unset PASS
  if [[ -n "$KV_TOUCHED" ]]; then
    az keyvault show -n "$KV" --query "$VAULT_QUERY" -o json | jq . > "$OUT/vault-network-after.json"
    if diff -q "$OUT/vault-network-before.json" "$OUT/vault-network-after.json" >/dev/null; then
      log "OK vault network configuration restored exactly"
    else
      log "ALERT vault network configuration differs from the one captured before: compare the two JSON files"
      rc=2
    fi
    remaining="$(az role assignment list --assignee "$ME" --scope "$DEV_RG_SCOPE" --role "Key Vault Secrets User" --query 'length(@)' -o tsv)"
    if [[ "$remaining" == "0" ]]; then log "OK no vault data role left for the administrator"; else log "ALERT a vault data role is still assigned"; rc=2; fi
  fi
  [[ -n "$SUB_ROLE_ID" ]] && { log "ALERT the temporary subscription data reader could not be removed"; rc=2; }
  (( rc == 0 )) && log "Export completed and verified" || log "Export ended with errors (exit code $rc)"
  seal
  echo; echo "Evidence sealed in $OUT"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# --- 1. Application images (OCI image layout, every platform and attestation) --------
# The registry token is passed through stdin and never stored by this script.
az acr login -n "$ACR" --expose-token --query accessToken -o tsv \
  | skopeo login --username 00000000-0000-0000-0000-000000000000 --password-stdin "$ACR.azurecr.io" >/dev/null
mapfile -t TAGS < <(az acr repository show-tags -n "$ACR" --repository "$IMAGE_REPO" -o tsv)
(( ${#TAGS[@]} > 0 )) || die "No tag in $ACR/$IMAGE_REPO."
LAYOUT="$WORK/images-oci"
for tag in "${TAGS[@]}"; do
  # --preserve-digests: fail rather than convert the manifests (a conversion would change the digests).
  skopeo copy --all --preserve-digests --quiet "docker://$ACR.azurecr.io/$IMAGE_REPO:$tag" "oci:$LAYOUT:$tag"
  want="$(az acr repository show -n "$ACR" --image "$IMAGE_REPO:$tag" --query digest -o tsv)"
  have="$(jq -r --arg t "$tag" '.manifests[] | select(.annotations["org.opencontainers.image.ref.name"] == $t) | .digest' "$LAYOUT/index.json")"
  [[ "$have" == "$want" ]] || die "Digest of $IMAGE_REPO:$tag in the layout ($have) differs from the registry ($want)."
  log "OK image $IMAGE_REPO:$tag copied, digest ${want:0:19}… equals the registry"
done
# Completeness: every blob referenced by every index and manifest is present, with the right hash.
if ! python3 - "$LAYOUT" > "$WORK/images-check.txt" <<'PY_CHECK'
import hashlib, json, os, sys
root = sys.argv[1]
seen, missing, corrupt = set(), [], []
counts = {"indexes": 0, "manifests": 0, "blobs": 0, "bytes": 0}

def path(digest):
    algo, value = digest.split(":", 1)
    return os.path.join(root, "blobs", algo, value)

def check(desc):
    digest = desc["digest"]
    if digest in seen:
        return None
    seen.add(digest)
    p = path(digest)
    if not os.path.exists(p):
        missing.append(digest)
        return None
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    if "sha256:" + h.hexdigest() != digest:
        corrupt.append(digest)
        return None
    counts["blobs"] += 1
    counts["bytes"] += os.path.getsize(p)
    return p

def walk(desc):
    p = check(desc)
    if p is None:
        return
    doc = json.load(open(p))
    if "manifests" in doc:
        counts["indexes"] += 1
        for child in doc["manifests"]:
            walk(child)
    else:
        counts["manifests"] += 1
        for leaf in [doc["config"], *doc.get("layers", [])]:
            check(leaf)

for top in json.load(open(os.path.join(root, "index.json")))["manifests"]:
    walk(top)
print(json.dumps({**counts, "missing": missing, "corrupt": corrupt}))
sys.exit(1 if missing or corrupt or counts["manifests"] == 0 else 0)
PY_CHECK
then
  die "The OCI layout is incomplete: $(cat "$WORK/images-check.txt")"
fi
cp "$WORK/images-check.txt" "$OUT/images-check.json"
log "OK OCI layout complete: $(jq -r '"\(.indexes) index(es), \(.manifests) manifest(s), \(.blobs) blobs, \(.bytes) bytes, 0 missing, 0 corrupt"' "$OUT/images-check.json")"
tar -C "$WORK" -cf "$OUT/images-$IMAGE_REPO-oci.tar" images-oci
log "OK OCI layout archived ($(du -h "$OUT/images-$IMAGE_REPO-oci.tar" | cut -f1)); images contain no secret by design, so this archive is not encrypted"
rm -rf "$LAYOUT"

# --- 2. Terraform states ---------------------------------------------------------------
for entry in "${STATES[@]}"; do
  container="${entry%%|*}"; key="${entry#*|}"
  file="$WORK/states/${container}__${key//\//_}"
  if [[ "$container" == "tfstate-governance" && -z "$SUB_ROLE_ID" ]]; then
    SUB_ROLE_ID="$(az role assignment create --assignee-object-id "$ME" --assignee-principal-type User \
      --role "Storage Blob Data Reader" --scope "/subscriptions/$SUB" --query id -o tsv)"
    log "BREAK-GLASS temporary Storage Blob Data Reader at subscription scope granted"
  fi
  retry "$PROPAGATION_LIMIT" az storage blob download --auth-mode login --account-name "$SA" \
    -c "$container" -n "$key" -f "$file" -o none >/dev/null || die "Could not download $container/$key."
  jq -e '.version and .serial and .lineage' "$file" >/dev/null || die "$container/$key is not a Terraform state."
  remote_md5="$(az storage blob show --auth-mode login --account-name "$SA" -c "$container" -n "$key" \
                --query properties.contentSettings.contentMd5 -o tsv)"
  local_md5="$(openssl md5 -binary "$file" | base64)"
  if [[ -n "$remote_md5" && "$remote_md5" != "$local_md5" ]]; then die "Content-MD5 of $container/$key differs."; fi
  md5_note="$([[ -n "$remote_md5" ]] && echo "Content-MD5 equal" || echo "no Content-MD5 on the blob")"
  log "OK state $container/$key: serial $(jq .serial "$file"), $(jq '.resources | length' "$file") resources, $md5_note"
done
revoke_sub_reader

# --- 3. Log Analytics tables (fixed 30-day window) ---------------------------------------
WINDOW="$(date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%SZ)/$(date -u +%Y-%m-%dT%H:%M:%SZ)"
for table in "${TABLES[@]}"; do
  az monitor log-analytics query -w "$WS_ID" -t "$WINDOW" --analytics-query "$table" -o json > "$WORK/logs/$table.json"
  exported="$(jq length "$WORK/logs/$table.json")"
  counted="$(az monitor log-analytics query -w "$WS_ID" -t "$WINDOW" --analytics-query "$table | count" --query '[0].Count' -o tsv)"
  [[ "$exported" == "$counted" ]] || die "$table: $exported rows exported, $counted counted."
  log "OK table $table: $exported rows (count query agrees)"
done

# --- 4. Key Vault secrets (break-glass) ---------------------------------------------------
KV_TOUCHED=1
KV_ROLE_ID="$(az role assignment create --assignee-object-id "$ME" --assignee-principal-type User \
  --role "Key Vault Secrets User" --scope "$DEV_RG_SCOPE" --query id -o tsv)"
log "BREAK-GLASS temporary Key Vault Secrets User granted at the scope of $DEV_RG"
az keyvault network-rule add -n "$KV" --ip-address "$MYIP/32" -o none; KV_RULE=1
az keyvault update -n "$KV" --public-network-access Enabled -o none; KV_OPENED=1
log "BREAK-GLASS vault public access enabled for this workstation's IP only"
mapfile -t SECRETS < <(retry "$PROPAGATION_LIMIT" az keyvault secret list --vault-name "$KV" --query "[].name" -o tsv)
(( ${#SECRETS[@]} > 0 )) || die "No secret listed after $PROPAGATION_LIMIT s (role or network rule not effective, or empty vault)."
for name in "${SECRETS[@]}"; do
  # jq -j writes the exact value, without the newline that -o tsv would add.
  az keyvault secret show --vault-name "$KV" -n "$name" -o json | jq -j .value > "$WORK/secrets/$name"
  version="$(az keyvault secret show --vault-name "$KV" -n "$name" --query id -o tsv | awk -F/ '{print $NF}')"
  log "OK secret $name read (version ${version:0:8}…)"
done
close_vault

# --- 5. Encrypted archive, then verification by decryption -------------------------------
# The manifest is written outside the tree, then moved in: it must not list itself.
( cd "$WORK" && find . -type f -print0 | sort -z | xargs -0 sha256sum ) > "$VERIFY.manifest"
mv "$VERIFY.manifest" "$WORK/MANIFEST.sha256"
tar -C "$WORK" -czf - . | gpg --batch --yes --pinentry-mode loopback --passphrase-fd 3 \
  --symmetric --cipher-algo AES256 -o "$OUT/export.tar.gz.gpg" 3< <(printf '%s' "$PASS")
gpg --batch --pinentry-mode loopback --passphrase-fd 3 --decrypt "$OUT/export.tar.gz.gpg" \
  3< <(printf '%s' "$PASS") 2>/dev/null | tar -C "$VERIFY" -xzf -
( cd "$VERIFY" && sha256sum -c --quiet MANIFEST.sha256 ) || die "The decrypted archive does not match its manifest."
log "OK archive decrypted and checked against its manifest ($(wc -l < "$WORK/MANIFEST.sha256") files)"

# Public manifest: file names and sizes only (no hash of a secret value outside the archive).
( cd "$WORK" && find . -type f ! -name MANIFEST.sha256 -printf '%P %s bytes\n' | sort ) > "$OUT/manifest-public.txt"