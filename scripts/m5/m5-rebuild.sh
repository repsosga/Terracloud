#!/usr/bin/env bash
# =============================================================================
# M5 — timed rebuild of the TerraCloud workload (L9 MUST 4).
#
# Scenario (decided 2026-12-16): loss of the dev resource group and everything
# in it. The foundation (state backend, CI identities, GitHub configuration,
# guard set) is not destroyed; it is proven by the check scripts at the end.
#
# Steps (each one timed; the script pauses before every destructive or
# Terraform apply step):
#    0  preconditions and barrier: off-site export copy verified, archive
#       decrypted with the passphrase, Terraform backends reachable
#    1  disaster: lift the vault lock, az group delete        -> clock starts;
#       then wait until the Activity Log shows no deletion for 10 minutes
#       (M5 2026-12-17: the deletion made a second pass after the CLI returned)
#    2  purge the soft-deleted vault (the secret then only exists in the export)
#    3  terraform apply of environments/dev by the administrator (plan read first);
#       orphaned diagnostic settings that reattach to recreated resources are imported
#    4  restore the application images from the export into the new registry,
#       through the registry HTTP API (scripts/m5/push-oci-layout.py)
#    5  restore app-demo-secret from the export (break-glass, closed by a trap)
#    6  restart the web app, wait for GET /health = 200      -> SERVICE RTO
#    7  terraform apply of bootstrap/ by the administrator (plan read first)
#    8  governance re-applied by the CI governance workflow (policy back)
#    9  bootstrap/create-ci-identities.py --create (CI roles, ABAC on the new principal)
#   10  bootstrap/guard-alerts.sh (vault lock back)
#   11  checks: the three check scripts, the CI dev workflow regains control,
#       local plan of environments/dev without change        -> POSTURE RTO
#
# Usage (from the repository root, on an up-to-date main):
#   ALERT_EMAIL=<guard address> OFFSITE_DIR=<off-site copy of the export> scripts/m5/m5-rebuild.sh
#   Resume after a failure:   ... scripts/m5/m5-rebuild.sh --resume evidence/m5-<ts> --from <step>
# Output: evidence/m5-<timestamp>/ (ignored by Git), sealed read-only at the end.
# =============================================================================
set -euo pipefail
umask 077

DEV_RG="rg-lp-tc-d-gwc-001"
LOCATION="germanywestcentral"
KV_LOCK="lock-lp-tc-d-gwc-kv-001"
IMAGE_REPO="terracloud-api"
EXPORT_DIR_DEFAULT="evidence/l9-export-20261215T223436Z"
SECRET_NAME="app-demo-secret"
HEALTH_TIMEOUT=1800
PROPAGATION_LIMIT=600
QUIET_PERIOD=600         # seconds without any deletion event before rebuilding

ts()   { date -u +%Y-%m-%dT%H:%M:%SZ; }
die()  { echo "STOP: $*" >&2; exit 1; }
log()  { echo "$(ts) $*" | tee -a "$OUT/timeline.txt"; }
mark() { echo "$1=$(date -u +%s)" >> "$OUT/times.env"; log "MARK $1"; }   # persisted for --resume
pause() { echo; read -rp ">>> $1 Type 'go' to continue: " a; [[ "$a" == "go" ]] || die "Stopped by the operator before: $1"; }
retry() { local limit=$1 start=$SECONDS out; shift
  until out=$("$@" 2>/dev/null); do (( SECONDS - start < limit )) || return 1; sleep 15; done; printf '%s' "$out"; }

# --- Arguments ----------------------------------------------------------------------
RESUME=""; FROM=0
while (( $# )); do
  case "$1" in
    --resume) RESUME="$2"; shift 2 ;;
    --from)   FROM="$2"; shift 2 ;;
    *) die "Unknown argument $1" ;;
  esac
done
[[ -z "$RESUME" || "$FROM" -ge 1 ]] || die "--resume needs --from <step>."

# --- Step 0: preconditions and barrier (always run, also when resuming) ----------------
[[ "$(git rev-parse --show-toplevel 2>/dev/null)" == "$PWD" ]] || die "Run this script from the repository root."
for tool in az terraform gpg jq gh curl tar python3 sha256sum shred; do command -v "$tool" >/dev/null || die "$tool is missing."; done
: "${ALERT_EMAIL:?Set ALERT_EMAIL (guard and alert address)}"
: "${OFFSITE_DIR:?Set OFFSITE_DIR (off-site copy of the export, e.g. /mnt/e/terracloud-export-20261215)}"
EXPORT_DIR="${EXPORT_DIR:-$EXPORT_DIR_DEFAULT}"
[[ "$(git branch --show-current)" == "main" ]] || die "Not on main."
git fetch -q origin main
[[ -z "$(git status --porcelain)" ]] || die "Working tree not clean."
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || die "main is not up to date with origin/main."
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."
gh auth status >/dev/null 2>&1 || die "gh is not signed in."
SUB="$(az account show --query id -o tsv)"
ME="$(az ad signed-in-user show --query id -o tsv)"
DEV_RG_SCOPE="/subscriptions/$SUB/resourceGroups/$DEV_RG"
[[ -f bootstrap/ci.auto.tfvars ]] || die "bootstrap/ci.auto.tfvars is missing (needed by the bootstrap apply)."

if [[ -n "$RESUME" ]]; then
  OUT="$RESUME"; [[ -f "$OUT/times.env" ]] || die "$OUT is not an M5 run folder."
  # shellcheck disable=SC1091
  source "$OUT/times.env"
  log "Resumed from step $FROM"
else
  OUT="evidence/m5-$(date -u +%Y%m%dT%H%M%SZ)"; mkdir -p "$OUT"; : > "$OUT/times.env"
  log "M5 started"
fi

echo "Barrier: off-site copy and passphrase."
( cd "$OFFSITE_DIR" && sha256sum -c --quiet SHA256SUMS ) || die "The off-site copy in $OFFSITE_DIR fails its checksums."
( cd "$EXPORT_DIR" && sha256sum -c --quiet SHA256SUMS ) || die "The local export in $EXPORT_DIR fails its checksums."
cmp -s "$OFFSITE_DIR/export.tar.gz.gpg" "$EXPORT_DIR/export.tar.gz.gpg" || die "The off-site archive differs from the local one."
WORK="$(mktemp -d)"
cleanup_work() { find "$WORK" -type f -exec shred -u {} + 2>/dev/null; rm -rf "$WORK"; }
read -rsp "Export passphrase: " PASS; echo
gpg --batch --pinentry-mode loopback --passphrase-fd 3 --decrypt "$EXPORT_DIR/export.tar.gz.gpg" 3< <(printf '%s' "$PASS") 2>/dev/null \
  | tar -C "$WORK" -xzf - || { cleanup_work; die "The archive does not decrypt with this passphrase."; }
unset PASS
( cd "$WORK" && sha256sum -c --quiet MANIFEST.sha256 ) || { cleanup_work; die "The decrypted archive fails its manifest."; }
[[ -s "$WORK/secrets/$SECRET_NAME" ]] || { cleanup_work; die "$SECRET_NAME is not in the archive."; }
tar -C "$WORK" -xf "$EXPORT_DIR/images-$IMAGE_REPO-oci.tar"
[[ -f "$WORK/images-oci/index.json" ]] || { cleanup_work; die "The image archive has no OCI layout."; }
log "OK barrier: off-site copy verified, archive decrypted and checked, image layout present"

# Break-glass state for step 5, closed by the trap whatever happens.
KV=""; KV_ROLE_ID=""; KV_OPENED=""; KV_RULE=""; MYIP=""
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
finish() {
  local rc=$?
  set +e
  close_vault
  cleanup_work
  if (( rc != 0 )); then
    log "M5 interrupted (exit code $rc). Fix the cause, then resume with: --resume $OUT --from <step>"
  fi
  exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT TERM

elapsed() { local s=$(( $2 - $1 )); printf '%dh%02dm%02ds' $((s/3600)) $((s%3600/60)) $((s%60)); }
tf_plan_guard() {   # $1 = root, $2 = plan file: refuse any deletion, print the summary
  terraform -chdir="$1" show -json "$2" > "$WORK/plan.json"
  jq -e '[.resource_changes[]? | select(.change.actions | index("delete"))] | length == 0' "$WORK/plan.json" >/dev/null \
    || die "The plan of $1 contains deletions: read it, nothing applied."
  jq -r '[.resource_changes[]? | .change.actions | join("+")] | group_by(.) | map("\(.[0]): \(length)") | join(", ")' "$WORK/plan.json" \
    | sed "s#^#$1 plan: #" | tee -a "$OUT/timeline.txt"
}
dispatch_and_watch() {   # $1 = workflow file
  local since; since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  gh workflow run "$1" --ref main
  local id=""
  for _ in $(seq 1 20); do
    id="$(gh run list --workflow "$1" --event workflow_dispatch --limit 5 --json databaseId,createdAt \
          --jq "[.[] | select(.createdAt >= \"$since\")][0].databaseId // empty")"
    [[ -n "$id" ]] && break; sleep 6
  done
  [[ -n "$id" ]] || die "The run of $1 did not appear."
  log "CI run $1: $id"
  gh run watch "$id" --exit-status >/dev/null || die "CI run $id of $1 failed: gh run view $id --log-failed"
  log "OK CI run $id of $1 succeeded"
}

step() { (( FROM <= $1 )); }

# --- Step 0 (first run only): the starting point is the normal state ---------------
if [[ -z "$RESUME" ]]; then
  [[ "$(az group exists -n "$DEV_RG")" == "true" ]] || die "$DEV_RG does not exist: nothing to destroy."
  KV="$(az keyvault list -g "$DEV_RG" --query '[0].name' -o tsv)"
  [[ -n "$KV" ]] || die "No vault in $DEV_RG."
  echo "KV_NAME=$KV" >> "$OUT/times.env"
  for root in environments/dev bootstrap; do
    terraform -chdir="$root" init -input=false >/dev/null || die "terraform init failed in $root: fix it before destroying anything."
  done
  log "OK Terraform backends reachable for environments/dev and bootstrap"
  echo
  echo "About to DESTROY $DEV_RG and everything in it, then purge vault $KV."
  read -rp ">>> Type the resource group name to confirm: " a
  [[ "$a" == "$DEV_RG" ]] || die "Confirmation failed."
fi
KV="${KV:-${KV_NAME:-}}"
[[ -n "$KV" ]] || die "Vault name unknown."
export TF_VAR_alert_email_address="$ALERT_EMAIL"

# --- Step 1: disaster ---------------------------------------------------------------------
if step 1; then
  lock_id="$(az lock list -g "$DEV_RG" --query "[?name=='$KV_LOCK'].id | [0]" -o tsv 2>/dev/null || true)"
  if [[ -n "$lock_id" ]]; then az lock delete --ids "$lock_id"; mark T_LOCK_LIFTED; fi
  mark T_DELETE_START
  az group delete -n "$DEV_RG" --yes
  mark T0
  log "DISASTER $DEV_RG deleted — clock started"
  # The deletion can keep running after the CLI returns: wait for a quiet Activity Log.
  # shellcheck disable=SC1091
  source "$OUT/times.env"
  since="$(date -u -d "@$T_DELETE_START" +%Y-%m-%dT%H:%M:%SZ)"
  while :; do
    last="$(az monitor activity-log list --resource-group "$DEV_RG" --start-time "$since" --max-events 5000 \
      --query "max([?contains(operationName.value, 'delete')].eventTimestamp)" -o tsv 2>/dev/null || true)"
    last_s="$(date -u -d "${last:-$since}" +%s)"
    quiet=$(( $(date -u +%s) - last_s ))
    (( quiet >= QUIET_PERIOD )) && break
    log "Deletion still active (last deletion event ${quiet}s ago), waiting"
    sleep 60
  done
  mark T1_QUIET; log "OK no deletion event for ${QUIET_PERIOD}s"
fi

# --- Step 2: purge the soft-deleted vault -------------------------------------------------
if step 2; then
  retry "$PROPAGATION_LIMIT" az keyvault show-deleted -n "$KV" --query name -o tsv >/dev/null \
    || die "Vault $KV not found in the soft-deleted vaults."
  pause "Step 2 PURGES vault $KV: irreversible, the secret will only exist in the export."
  az keyvault purge -n "$KV" --location "$LOCATION"
  if az keyvault show-deleted -n "$KV" -o none 2>/dev/null; then die "Vault $KV still soft-deleted after the purge."; fi
  mark T2; log "OK vault $KV purged"
fi

# --- Step 3: administrator apply of environments/dev ---------------------------------------
if step 3; then
  terraform -chdir=environments/dev plan -input=false -out=m5.tfplan >/dev/null
  tf_plan_guard environments/dev m5.tfplan
  echo "Full plan: terraform -chdir=environments/dev show m5.tfplan"
  pause "Step 3 APPLIES environments/dev as administrator. Read the plan first."
  # Orphaned diagnostic settings of deleted resources reattach to the recreated ones (documented
  # Azure behaviour): import them and apply again. Only diagnostic settings are imported this way.
  for attempt in 1 2 3; do
    if terraform -chdir=environments/dev apply -input=false m5.tfplan 2>&1 | tee "$WORK/apply.log"; then break; fi
    address="$(grep -oE 'with (azurerm_monitor_diagnostic_setting\.[A-Za-z0-9_-]+),' "$WORK/apply.log" | head -1 | sed -E 's/with (.*),/\1/')"
    id="$(grep -oE 'A resource with the ID "[^"]+" already exists' "$WORK/apply.log" | head -1 | sed -E 's/A resource with the ID "([^"]+)".*/\1/')"
    [[ -n "$address" && -n "$id" && "$attempt" -lt 3 ]] || die "terraform apply of environments/dev failed: see the output above."
    log "Orphaned diagnostic setting found for $address: importing it"
    terraform -chdir=environments/dev import -input=false "$address" "$id"
    terraform -chdir=environments/dev plan -input=false -out=m5.tfplan >/dev/null
    tf_plan_guard environments/dev m5.tfplan
    pause "Step 3 APPLIES environments/dev again after the import. Read the new plan first."
  done
  rm -f environments/dev/m5.tfplan
  mark T3; log "OK environments/dev applied"
fi
ACR="$(az acr list -g "$DEV_RG" --query '[0].name' -o tsv)"
WEBAPP="$(az webapp list -g "$DEV_RG" --query '[0].name' -o tsv)"

# --- Step 4: restore the images from the export ----------------------------------------------
if step 4; then
  [[ -n "$ACR" ]] || die "No registry in $DEV_RG."
  # skopeo cannot read back an OCI layout holding Docker media types (M5 2026-12-17): push
  # every blob and every manifest byte for byte through the registry HTTP API instead.
  scripts/m5/push-oci-layout.py "$WORK/images-oci" "$ACR" "$IMAGE_REPO" | tee -a "$OUT/timeline.txt"
  while read -r tag want; do
    have="$(az acr repository show -n "$ACR" --image "$IMAGE_REPO:$tag" --query digest -o tsv)"
    [[ "$have" == "$want" ]] || die "Restored digest of $tag ($have) differs from the export ($want)."
    log "OK image $IMAGE_REPO:$tag in the registry, digest ${want:0:19}… equals the export"
  done < <(jq -r '.manifests[] | "\(.annotations["org.opencontainers.image.ref.name"]) \(.digest)"' "$WORK/images-oci/index.json")
  mark T4
fi

# --- Step 5: restore the secret from the export (break-glass) ----------------------------------
if step 5; then
  MYIP="$(curl -fsS https://api.ipify.org)"
  [[ "$MYIP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "Could not determine this workstation's public IPv4 address."
  VAULT_QUERY="{public:properties.publicNetworkAccess, acl:properties.networkAcls}"
  az keyvault show -n "$KV" --query "$VAULT_QUERY" -o json | jq . > "$OUT/vault-network-before-restore.json"
  KV_ROLE_ID="$(az role assignment create --assignee-object-id "$ME" --assignee-principal-type User \
    --role "Key Vault Secrets Officer" --scope "$DEV_RG_SCOPE" --query id -o tsv)"
  log "BREAK-GLASS temporary Key Vault Secrets Officer granted at the scope of $DEV_RG"
  az keyvault network-rule add -n "$KV" --ip-address "$MYIP/32" -o none; KV_RULE=1
  az keyvault update -n "$KV" --public-network-access Enabled -o none; KV_OPENED=1
  log "BREAK-GLASS vault public access enabled for this workstation's IP only"
  retry "$PROPAGATION_LIMIT" az keyvault secret set --vault-name "$KV" -n "$SECRET_NAME" \
    --file "$WORK/secrets/$SECRET_NAME" --encoding utf-8 --query id -o tsv >/dev/null \
    || die "The secret could not be written after $PROPAGATION_LIMIT s."
  log "OK secret $SECRET_NAME restored from the export"
  close_vault
  az keyvault show -n "$KV" --query "$VAULT_QUERY" -o json | jq . > "$OUT/vault-network-after-restore.json"
  diff -q "$OUT/vault-network-before-restore.json" "$OUT/vault-network-after-restore.json" >/dev/null \
    || die "Vault network configuration differs after the restore: compare the two JSON files."
  [[ -z "$KV_ROLE_ID" ]] || die "The temporary vault role is still assigned."
  log "OK vault network configuration restored exactly, no temporary role left"
  mark T5
fi

# --- Step 6: service back -> SERVICE RTO --------------------------------------------------------------
if step 6; then
  [[ -n "$WEBAPP" ]] || die "No web app in $DEV_RG."
  HOST="$(az webapp show -g "$DEV_RG" -n "$WEBAPP" --query defaultHostName -o tsv)"
  az webapp restart -g "$DEV_RG" -n "$WEBAPP"
  log "Web app restarted, waiting for https://$HOST/health"
  start=$SECONDS
  until [[ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "https://$HOST/health")" == "200" ]]; do
    (( SECONDS - start < HEALTH_TIMEOUT )) || die "/health not 200 after $HEALTH_TIMEOUT s: check the container logs."
    sleep 20
  done
  mark T_SERVICE
  # shellcheck disable=SC1091
  source "$OUT/times.env"
  log "SERVICE BACK: GET /health = 200 — service RTO $(elapsed "$T0" "$T_SERVICE")"
fi

# --- Step 7: administrator apply of bootstrap/ ---------------------------------------------------------
if step 7; then
  terraform -chdir=bootstrap plan -input=false -out=m5.tfplan >/dev/null
  tf_plan_guard bootstrap m5.tfplan
  echo "Full plan: terraform -chdir=bootstrap show m5.tfplan"
  pause "Step 7 APPLIES bootstrap/ as administrator. Read the plan first."
  terraform -chdir=bootstrap apply -input=false m5.tfplan
  rm -f bootstrap/m5.tfplan
  mark T7; log "OK bootstrap applied"
fi

# --- Step 8: governance re-applied by its own CI -------------------------------------------------------
if step 8; then
  dispatch_and_watch terraform-governance-main.yml
  n="$(az policy assignment list --scope "$DEV_RG_SCOPE" --query "[?name=='deny-webapp-mi-attach'] | length(@)" -o tsv)"
  [[ "$n" == "1" ]] || die "Policy assignment deny-webapp-mi-attach not found on $DEV_RG."
  mark T8; log "OK policy deny-webapp-mi-attach back on $DEV_RG"
fi

# --- Step 9: CI identities (roles, ABAC on the new web app principal) -------------------------------------
if step 9; then
  echo ">>> Step 9: bootstrap/create-ci-identities.py --create (answer its own confirmation)"
  PYTHONUNBUFFERED=1 bootstrap/create-ci-identities.py --create 2>&1 | tee "$OUT/step9-ci-identities.log" || die "create-ci-identities.py reported missing, pending or drift: re-run it, then resume --from 9."
  mark T9; log "OK CI identities restored"
fi

# --- Step 10: vault lock back ------------------------------------------------------------------------------
if step 10; then
  echo ">>> Step 10: bootstrap/guard-alerts.sh (answer its own confirmation)"
  # Output kept (M5 2026-12-17: a masked failure of this step could not be explained).
  ALERT_EMAIL="$ALERT_EMAIL" bootstrap/guard-alerts.sh 2>&1 | tee "$OUT/step10-guard.log"
  [[ -n "$(az lock list -g "$DEV_RG" --query "[?name=='$KV_LOCK'].id | [0]" -o tsv)" ]] || die "Vault lock not recreated."
  mark T10; log "OK vault lock $KV_LOCK recreated"
fi

# --- Step 11: posture back -> POSTURE RTO ---------------------------------------------------------------------
if step 11; then
  echo ">>> Step 11: the three check scripts (answer their confirmations)"
  bootstrap/create-state-backend.sh 2>&1 | tee "$OUT/step11-state-backend.log" || die "State backend check failed."
  PYTHONUNBUFFERED=1 bootstrap/create-ci-identities.py 2>&1 | tee "$OUT/step11-ci-identities.log" || die "CI identities check failed."
  PYTHONUNBUFFERED=1 bootstrap/create-github-config.py 2>&1 | tee "$OUT/step11-github-config.log" || die "GitHub configuration check failed."
  log "OK three check scripts compliant"
  n="$(az monitor activity-log alert list -g "$DEV_RG" --query 'length(@)' -o tsv)"
  [[ "$n" -ge 2 ]] || die "The dev alerts (kv-001, diag-001) are not back."
  dispatch_and_watch terraform-dev-main.yml
  terraform -chdir=environments/dev plan -input=false -detailed-exitcode >/dev/null && rc=0 || rc=$?
  [[ "$rc" == "0" ]] || die "Local plan of environments/dev is not empty (exit $rc): the rebuild has not converged."
  log "OK CI regained control, environments/dev converged (empty plan)"
  mark T_POSTURE
  # shellcheck disable=SC1091
  source "$OUT/times.env"
  log "POSTURE BACK — posture RTO $(elapsed "$T0" "$T_POSTURE"), exposure window $(elapsed "$T_SERVICE" "$T_POSTURE")"
  jq -n --argjson t0 "$T0" --argjson ts "$T_SERVICE" --argjson tp "$T_POSTURE" \
    '{clock_start: ($t0|todate), service_back: ($ts|todate), posture_back: ($tp|todate),
      service_rto_s: ($ts - $t0), posture_rto_s: ($tp - $t0), exposure_window_s: ($tp - $ts)}' > "$OUT/rto.json"
  ( cd "$OUT" && sha256sum -- * > SHA256SUMS ); chmod -R a-w "$OUT"
  echo; echo "M5 completed. Evidence sealed in $OUT"
  echo "Next: scripts/l9/detection-delays.py <T_LOCK_LIFTED - 1 min> <now> to measure the detection of the disaster."
fi