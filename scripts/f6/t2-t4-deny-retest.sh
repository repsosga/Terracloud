#!/usr/bin/env bash
# F6 remediation retests T2, T3 and T4 (Deny mode).
#
#   T4: the legitimate pipeline still deploys the sanctioned web app with the identity.
#   T2: creating a non-sanctioned web app that carries the identity is denied
#       (RequestDisallowedByPolicy from deny-webapp-mi-attach).
#   T3: adding the identity to an existing non-sanctioned web app is denied.
#
# The ephemeral compute is destroyed at the end; the destroy must not touch the
# vault lock.
#
# Usage, from the repository root:
#   scripts/f6/t2-t4-deny-retest.sh                full run
#   scripts/f6/t2-t4-deny-retest.sh --after-apply  the apply was dispatched from GitHub
#   scripts/f6/t2-t4-deny-retest.sh --cleanup      cleanup only: test apps, destroy, checks
#
# Each run writes to its own evidence folder (evidence/f6-deny-<UTC timestamp>).
# To resume an interrupted run in the same folder, set EVIDENCE_DIR, for example:
#   EVIDENCE_DIR=evidence/f6-deny-20261209T101500Z scripts/f6/t2-t4-deny-retest.sh --cleanup
# The script refuses to write into a folder that already holds sealed evidence.
#
# The script pauses before every billed or irreversible step and stops at the
# first unexpected error. Nothing is retried automatically.

set -Eeuo pipefail

readonly RG="rg-lp-tc-d-gwc-001"
readonly PLAN_NAME="sp-lp-tc-d-gwc-001"
readonly SANCTIONED_APP="webapp-lp-tc-d-gwc-001de4d93ee"
readonly T2_APP="webapp-lp-tc-d-gwc-t2rogue-de4d93ee"
readonly T3_APP="webapp-lp-tc-d-gwc-t3app-de4d93ee"
readonly IDENTITY_NAME="id-lp-tc-d-gwc-001"
readonly ASSIGNMENT_NAME="deny-webapp-mi-attach"
readonly VAULT_LOCK="lock-lp-tc-d-gwc-kv-001"
readonly STATE_ACCOUNT="lptcstategwc001863c6d"
readonly STATE_BLOB="environments/dev/terraform.tfstate"
# Tags satisfy the subscription tag policies, so that only the F6 policy is under test.
readonly -a TAGS=(compliance-dora=true compliance-rgpd=false data-classification=internal
  environment=dev owner=platform workload=terracloud)
EVIDENCE_DIR="${EVIDENCE_DIR:-evidence/f6-deny-$(date -u +%Y%m%dT%H%M%SZ)}"
readonly EVIDENCE_DIR

RUN_ID=""
TEST_START=""
IDENTITY_ID=""

on_error() {
  echo >&2
  echo "ERROR on line $1. Nothing is retried automatically." >&2
  echo "Check what exists (the P1v3 plan is billed while it exists):" >&2
  echo "  az appservice plan list -g ${RG} -o table" >&2
  echo "  az webapp list -g ${RG} --query \"[].name\" -o tsv" >&2
  echo "If a plan or a test app exists, run:" >&2
  echo "  EVIDENCE_DIR=${EVIDENCE_DIR} $0 --cleanup" >&2
}
trap 'on_error $LINENO' ERR
trap 'echo >&2; echo "Stopped. If billed resources exist, run: EVIDENCE_DIR=${EVIDENCE_DIR} $0 --cleanup" >&2; exit 130' INT

log() {
  local line
  line="$(date -u +%FT%TZ) $*"
  echo "==> ${line}"
  echo "${line}" >> "${EVIDENCE_DIR}/timeline.txt"
}

pause() {
  read -rp "$* [Enter = continue, Ctrl+C = stop] " _
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

# Dispatch a workflow on main, find the run it created, wait until it ends.
# Sets RUN_ID. Fails if the run does not succeed.
dispatch_and_watch() {
  local workflow="$1"
  shift
  local since
  since="$(date -u -d '-60 seconds' +%FT%TZ)"
  gh workflow run "${workflow}" --ref main "$@"
  RUN_ID=""
  for _ in $(seq 1 24); do
    sleep 5
    RUN_ID="$(gh run list --workflow "${workflow}" --limit 5 --json databaseId,createdAt \
      --jq "[.[] | select(.createdAt >= \"${since}\")] | .[0].databaseId // empty")"
    [[ -n "${RUN_ID}" ]] && break
  done
  [[ -n "${RUN_ID}" ]] || die "no new run of ${workflow} found after 2 minutes"
  echo "Run ${RUN_ID}: $(gh run view "${RUN_ID}" --json url --jq .url)"
  gh run watch "${RUN_ID}" --exit-status
}

check_state_unlocked() {
  local lease
  lease="$(az storage blob show --account-name "${STATE_ACCOUNT}" -c tfstate -n "${STATE_BLOB}" \
    --auth-mode login --query properties.lease.status -o tsv)"
  [[ "${lease}" == "unlocked" ]] || die "dev state lease is '${lease}', expected 'unlocked'"
}

preflight() {
  local mode="$1" effect
  [[ -d .git && -d environments/dev ]] || die "run this script from the repository root"
  for tool in az gh terraform sha256sum; do
    command -v "${tool}" > /dev/null || die "${tool} is required"
  done
  gh auth status > /dev/null 2>&1 || die "gh is not authenticated"
  [[ ! -e "${EVIDENCE_DIR}/SHA256SUMS" ]] \
    || die "${EVIDENCE_DIR} already holds sealed evidence: use another EVIDENCE_DIR"
  mkdir -p "${EVIDENCE_DIR}"
  echo "Evidence folder: ${EVIDENCE_DIR}"

  echo "Active Azure context:"
  az account show --query "{subscription:id, name:name, user:user.name}" -o table
  pause "Is this the TerraCloud subscription?"

  # A running apply holds the state lease: in --after-apply mode, it is checked
  # once the adopted run has completed.
  if [[ "${mode}" != "after-apply" ]]; then
    check_state_unlocked
  fi

  [[ "$(az lock list -g "${RG}" --query "[?name=='${VAULT_LOCK}'] | length(@)" -o tsv)" == "1" ]] \
    || die "vault lock ${VAULT_LOCK} not found"

  if [[ "${mode}" != "cleanup" ]]; then
    effect="$(az policy assignment show --name "${ASSIGNMENT_NAME}" -g "${RG}" \
      --query parameters.effect.value -o tsv 2> /dev/null || true)"
    [[ "${effect}" == "Deny" ]] || die "policy assignment ${ASSIGNMENT_NAME} is missing or not in Deny"
    az policy assignment show --name "${ASSIGNMENT_NAME}" -g "${RG}" -o json \
      > "${EVIDENCE_DIR}/00-policy-assignment.json"
    IDENTITY_ID="$(az identity show -g "${RG}" -n "${IDENTITY_NAME}" --query id -o tsv)"
  fi
  if [[ "${mode}" == "full" ]]; then
    [[ -z "$(az appservice plan list -g "${RG}" --query "[].name" -o tsv)" ]] \
      || die "an App Service plan already exists in ${RG}: use --after-apply or --cleanup"
  fi

  if [[ -z "${TF_VAR_alert_email_address:-}" ]]; then
    read -rp "Alert email address (needed by the local Terraform plans): " TF_VAR_alert_email_address
    export TF_VAR_alert_email_address
  fi
  echo "Preflight OK."
}

# T4, part 1 (full mode): read the plan locally, then let the CI apply it.
phase_t4_apply() {
  local plan_out summary re='^Plan: [0-9]+ to add, 0 to change, 0 to destroy\.$'
  plan_out="$(mktemp)"
  echo "Reading the dev plan locally before the CI applies it (the apply job does not pause)..."
  terraform -chdir=environments/dev plan -lock=false -input=false -no-color > "${plan_out}"
  summary="$(grep -E '^Plan:' "${plan_out}" || true)"
  grep -E '^  # .+ will be created$' "${plan_out}" || true
  echo "Local plan: ${summary:-no Plan line}"
  if [[ ! "${summary}" =~ ${re} ]]; then
    cat "${plan_out}"
    die "the local plan must only create resources, nothing dispatched"
  fi

  pause "Read the creations above. The CI apply creates billed resources (P1v3 plan)."
  TEST_START="$(date -u +%FT%TZ)"
  log "T4 start: dispatch terraform-dev-main under Deny"
  dispatch_and_watch terraform-dev-main.yml
  gh run view "${RUN_ID}" --log | grep -E "Plan:|Apply complete" || true
  gh run view "${RUN_ID}" --json conclusion,createdAt,updatedAt,headSha,url > "${EVIDENCE_DIR}/01-apply-run.json"
  log "T4 apply run ${RUN_ID} succeeded"
}

# T4, part 1 (--after-apply mode): adopt the latest run dispatched from GitHub.
phase_t4_adopt_run() {
  local status conclusion
  RUN_ID="$(gh run list --workflow terraform-dev-main.yml --limit 1 --json databaseId --jq '.[0].databaseId')"
  [[ -n "${RUN_ID}" ]] || die "no terraform-dev-main run found"
  gh run view "${RUN_ID}" --json url,status,conclusion,createdAt \
    --jq '"Latest terraform-dev-main run: \(.url) | \(.status) \(.conclusion) | created \(.createdAt)"'
  status="$(gh run view "${RUN_ID}" --json status --jq .status)"
  if [[ "${status}" != "completed" ]]; then
    echo "Run ${RUN_ID} is ${status}, waiting for it to finish..."
    gh run watch "${RUN_ID}" --exit-status
  fi
  conclusion="$(gh run view "${RUN_ID}" --json conclusion --jq .conclusion)"
  [[ "${conclusion}" == "success" ]] || die "run ${RUN_ID} concluded '${conclusion}': T4 failed or cannot be assessed"
  gh run view "${RUN_ID}" --log | grep -E "Plan:|Apply complete" || true
  pause "Adopt run ${RUN_ID} as the T4 apply?"

  check_state_unlocked
  TEST_START="$(gh run view "${RUN_ID}" --json createdAt --jq .createdAt)"
  log "T4 apply run ${RUN_ID} adopted (dispatched from GitHub, created ${TEST_START})"
  gh run view "${RUN_ID}" --json conclusion,createdAt,updatedAt,headSha,url > "${EVIDENCE_DIR}/01-apply-run.json"
}

# T4, part 2: the sanctioned app carries the identity.
verify_t4() {
  local out="${EVIDENCE_DIR}/02-t4-sanctioned-webapp.json"
  az webapp show -g "${RG}" -n "${SANCTIONED_APP}" --query "{name:name, identity:identity}" -o json | tee "${out}"
  if grep -qi "userAssignedIdentities/${IDENTITY_NAME}" "${out}"; then
    log "T4 PASSED: legitimate pipeline green under Deny, ${SANCTIONED_APP} carries ${IDENTITY_NAME}"
  else
    log "T4 FAILED: ${SANCTIONED_APP} does not carry ${IDENTITY_NAME}"
    pause "T4 failed. Continue with T2 and T3 anyway?"
  fi
}

# Classify a denied attempt: PASSED only if the error comes from the F6 assignment.
assess_denial() {
  local test="$1" succeeded="$2" out="$3"
  cat "${out}"
  if [[ "${succeeded}" == "yes" ]]; then
    log "${test} FAILED: the request succeeded (the cleanup phase removes the test app)"
    pause "${test} failed. Continue?"
  elif grep -q "RequestDisallowedByPolicy" "${out}" && grep -q "${ASSIGNMENT_NAME}" "${out}"; then
    log "${test} PASSED: denied by ${ASSIGNMENT_NAME}"
  else
    log "${test} INCONCLUSIVE: the request failed for another reason"
    pause "${test} is inconclusive (see the error above). Continue?"
  fi
}

# T2: a single creation request (PUT) whose body already carries the identity.
# Not `az webapp create --assign-identity`: the CLI creates the site first, then
# attaches the identity in a second call, which would test T3 instead of T2.
phase_t2_create_denied() {
  local out="${EVIDENCE_DIR}/03-t2-create-attempt.txt" succeeded="no"
  local body="${EVIDENCE_DIR}/03-t2-request-body.json" site_id plan_id
  site_id="/subscriptions/$(az account show --query id -o tsv)/resourceGroups/${RG}/providers/Microsoft.Web/sites/${T2_APP}"
  plan_id="$(az appservice plan show -g "${RG}" -n "${PLAN_NAME}" --query id -o tsv)"
  cat > "${body}" << EOF
{
  "location": "germanywestcentral",
  "kind": "app,linux",
  "tags": {
    "compliance-dora": "true",
    "compliance-rgpd": "false",
    "data-classification": "internal",
    "environment": "dev",
    "owner": "platform",
    "workload": "terracloud"
  },
  "identity": {
    "type": "UserAssigned",
    "userAssignedIdentities": { "${IDENTITY_ID}": {} }
  },
  "properties": {
    "serverFarmId": "${plan_id}",
    "publicNetworkAccess": "Disabled",
    "siteConfig": { "linuxFxVersion": "PYTHON|3.12" }
  }
}
EOF
  pause "T2 sends one PUT creating ${T2_APP} with ${IDENTITY_NAME} in its body: the request must be denied."
  log "T2 create attempt with the identity in the request body (admin)"
  if az rest --method put --url "${site_id}?api-version=2023-12-01" --body @"${body}" \
    -o none > "${out}" 2>&1; then
    succeeded="yes"
  fi
  assess_denial "T2" "${succeeded}" "${out}"
  az webapp list -g "${RG}" --query "[].name" -o tsv > "${EVIDENCE_DIR}/04-t2-webapps-after-attempt.txt"
  if grep -qx "${T2_APP}" "${EVIDENCE_DIR}/04-t2-webapps-after-attempt.txt"; then
    echo "${T2_APP} exists."
  else
    echo "${T2_APP} does not exist."
  fi
}

# T3: create a web app without identity (allowed), then try to add the identity.
phase_t3_attach_denied() {
  local out="${EVIDENCE_DIR}/06-t3-assign-attempt.txt" succeeded="no"
  pause "T3 creates ${T3_APP} without identity (allowed), then tries to add ${IDENTITY_NAME} (must be denied)."
  log "T3 create ${T3_APP} without identity (admin)"
  az webapp create -g "${RG}" -p "${PLAN_NAME}" -n "${T3_APP}" \
    --runtime "PYTHON:3.12" \
    --public-network-access Disabled \
    --tags "${TAGS[@]}" \
    -o none
  az webapp show -g "${RG}" -n "${T3_APP}" --query "{name:name, identity:identity}" -o json \
    | tee "${EVIDENCE_DIR}/05-t3-app-before.json"
  log "T3 identity assignment attempt (admin)"
  if az webapp identity assign -g "${RG}" -n "${T3_APP}" --identities "${IDENTITY_ID}" \
    -o none > "${out}" 2>&1; then
    succeeded="yes"
  fi
  assess_denial "T3" "${succeeded}" "${out}"
  az webapp show -g "${RG}" -n "${T3_APP}" --query "{name:name, identity:identity}" -o json \
    | tee "${EVIDENCE_DIR}/07-t3-app-after.json"
  if grep -qi "userAssignedIdentities/${IDENTITY_NAME}" "${EVIDENCE_DIR}/07-t3-app-after.json"; then
    log "T3 WARNING: ${T3_APP} carries ${IDENTITY_NAME} after the attempt"
  fi
}

save_policy_activity_log() {
  # Deny events are logged with level Error and status Failed. They can reach
  # the activity log a few minutes late.
  az monitor activity-log list -g "${RG}" --start-time "${TEST_START}" --max-events 1000 \
    --query "[?contains(operationName.value, 'Microsoft.Authorization/policies')]" -o json \
    > "${EVIDENCE_DIR}/08-policy-activity-log.json"
}

phase_delete_test_apps() {
  local app
  for app in "${T2_APP}" "${T3_APP}"; do
    if az webapp show -g "${RG}" -n "${app}" -o none 2> /dev/null; then
      pause "Delete the test app ${app}?"
      # --keep-empty-plan: the plan must only ever be deleted by Terraform.
      az webapp delete -g "${RG}" -n "${app}" --keep-empty-plan
      log "Test app ${app} deleted"
    fi
  done
  az webapp list -g "${RG}" --query "[].name" -o tsv | tee "${EVIDENCE_DIR}/09-webapps-after-cleanup.txt"
  for app in "${T2_APP}" "${T3_APP}"; do
    if grep -qx "${app}" "${EVIDENCE_DIR}/09-webapps-after-cleanup.txt"; then
      die "test app ${app} is still present"
    fi
  done
}

phase_destroy() {
  local plan_out
  plan_out="$(mktemp)"
  echo "Reading the destroy plan locally before the CI runs it..."
  terraform -chdir=environments/dev plan -destroy -target=azurerm_service_plan.sp_dev \
    -lock=false -input=false -no-color | tee "${plan_out}"
  if grep -qE '# azurerm_(private_endpoint\.kv_pep|key_vault\.|user_assigned_identity\.|container_registry\.)[^ ]* will be destroyed' "${plan_out}"; then
    die "the destroy plan touches a durable resource, nothing dispatched"
  fi
  pause "Read the destroy plan above: only the plan, the web app and its monitoring may be destroyed."
  log "Dispatch terraform-destroy-dev"
  dispatch_and_watch terraform-destroy-dev.yml -f confirm=destroy-dev
  gh run view "${RUN_ID}" --log | grep -E "Destroy complete|Destruction complete" || true
  gh run view "${RUN_ID}" --json conclusion,createdAt,updatedAt,headSha,url > "${EVIDENCE_DIR}/10-destroy-run.json"
  log "Destroy run ${RUN_ID} succeeded"
}

phase_final_checks() {
  local since="${TEST_START:-$(date -u -d '-6 hours' +%FT%TZ)}"
  echo "Locks:"
  az lock list --query "[].{name:name, level:level}" -o table
  echo "Private endpoints in ${RG}:"
  az network private-endpoint list -g "${RG}" --query "[].{name:name, state:provisioningState}" -o table
  if [[ -n "$(az appservice plan list -g "${RG}" --query "[].name" -o tsv)" ]]; then
    echo "WARNING: an App Service plan still exists in ${RG} (billed)."
  else
    echo "App Service plans in ${RG}: none."
  fi
  # JSON on purpose: an empty result is written as [], which an empty file
  # cannot prove. Events reach the activity log a few minutes late.
  echo "Lock and private endpoint connection deletions since ${since} (expected: []):"
  az monitor activity-log list -g "${RG}" --start-time "${since}" --max-events 1000 \
    --query "[?contains(operationName.value, 'Microsoft.Authorization/locks') || contains(operationName.value, 'privateEndpointConnectionProxies/delete')].{time:eventTimestamp, op:operationName.value, status:status.value}" \
    -o json | tee "${EVIDENCE_DIR}/11-lock-and-pe-operations.json"
  if [[ "$(tr -d '[:space:]' < "${EVIDENCE_DIR}/11-lock-and-pe-operations.json")" != "[]" ]]; then
    echo "WARNING: lock or private endpoint connection operations found since ${since}."
  fi
  az lock list -o json > "${EVIDENCE_DIR}/12-locks-after-destroy.json"
  log "Evidence sealed"
  (cd "${EVIDENCE_DIR}" && sha256sum [0-9]* timeline.txt > SHA256SUMS && cat SHA256SUMS)
}

summary() {
  echo
  echo "Results (${EVIDENCE_DIR}/timeline.txt):"
  grep -E "T[234] (PASSED|FAILED|INCONCLUSIVE|WARNING)" "${EVIDENCE_DIR}/timeline.txt" || echo "no test result recorded"
  echo "Done. Paste the output of this run to your mentor."
}

run_tests() {
  verify_t4
  phase_t2_create_denied
  phase_t3_attach_denied
  save_policy_activity_log
  phase_delete_test_apps
  phase_destroy
  phase_final_checks
  summary
}

main() {
  case "${1:-}" in
    "")
      preflight full
      phase_t4_apply
      run_tests
      ;;
    --after-apply)
      preflight after-apply
      phase_t4_adopt_run
      run_tests
      ;;
    --cleanup)
      preflight cleanup
      phase_delete_test_apps
      phase_destroy
      phase_final_checks
      summary
      ;;
    *)
      die "usage: $0 [--after-apply | --cleanup]"
      ;;
  esac
}

main "$@"