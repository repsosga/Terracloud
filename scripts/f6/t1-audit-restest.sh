#!/usr/bin/env bash
# F6 remediation retest T1 (Audit mode).
#
# Expected result: a web app that is not the sanctioned one but carries the
# privileged user-assigned identity is reported NonCompliant by the
# deny-webapp-mi-attach policy. The ephemeral compute is destroyed at the end,
# and the destroy must not touch the vault lock (F7 evidence).
#
# Usage, from the repository root:
#   scripts/f6/t1-audit-retest.sh                full run: apply, test, cleanup
#   scripts/f6/t1-audit-retest.sh --after-apply  the apply was dispatched from GitHub:
#                                                adopt the latest run, then test and clean up
#   scripts/f6/t1-audit-retest.sh --cleanup      cleanup only: rogue app, destroy, checks
#
# The script pauses before every billed or irreversible step and stops at the
# first error. Nothing is retried automatically.

set -Eeuo pipefail

readonly RG="rg-lp-tc-d-gwc-001"
readonly PLAN_NAME="sp-lp-tc-d-gwc-001"
readonly ROGUE_APP="webapp-lp-tc-d-gwc-t1rogue-de4d93ee"
readonly IDENTITY_NAME="id-lp-tc-d-gwc-001"
readonly ASSIGNMENT_NAME="deny-webapp-mi-attach"
readonly VAULT_LOCK="lock-lp-tc-d-gwc-kv-001"
readonly STATE_ACCOUNT="lptcstategwc001863c6d"
readonly STATE_BLOB="environments/dev/terraform.tfstate"
readonly EXPECTED_APPLY_PLAN="Plan: 5 to add, 0 to change, 0 to destroy."
readonly EVIDENCE_DIR="evidence/f6-t1"
readonly F7_EVIDENCE_DIR="evidence/f7-incident"

RUN_ID=""
T1_START=""

on_error() {
  echo >&2
  echo "ERROR on line $1. Nothing is retried automatically." >&2
  echo "Check what exists (the P1v3 plan is billed while it exists):" >&2
  echo "  az appservice plan list -g ${RG} -o table" >&2
  echo "  az webapp list -g ${RG} --query \"[].name\" -o tsv" >&2
  echo "If a plan or the rogue app exists, run: $0 --cleanup" >&2
}
trap 'on_error $LINENO' ERR
trap 'echo >&2; echo "Stopped. If billed resources exist, run: $0 --cleanup" >&2; exit 130' INT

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
  mkdir -p "${EVIDENCE_DIR}"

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
    [[ "${effect}" == "Audit" ]] || die "policy assignment ${ASSIGNMENT_NAME} is missing or not in Audit"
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

phase_a_apply() {
  local plan_out summary
  plan_out="$(mktemp)"
  echo "Reading the dev plan locally before the CI applies it (the apply job does not pause)..."
  terraform -chdir=environments/dev plan -lock=false -input=false -no-color > "${plan_out}"
  summary="$(grep -E '^Plan:' "${plan_out}" || true)"
  echo "Local plan: ${summary:-no Plan line}"
  if [[ "${summary}" != "${EXPECTED_APPLY_PLAN}" ]]; then
    cat "${plan_out}"
    die "unexpected local plan (expected '${EXPECTED_APPLY_PLAN}'), nothing dispatched"
  fi

  pause "Phase A creates billed resources (P1v3 plan) through the CI."
  T1_START="$(date -u +%FT%TZ)"
  log "T1 start: dispatch terraform-dev-main"
  dispatch_and_watch terraform-dev-main.yml
  gh run view "${RUN_ID}" --log | grep -E "Plan:|Apply complete" || true
  gh run view "${RUN_ID}" --json conclusion,createdAt,updatedAt,headSha,url > "${EVIDENCE_DIR}/02-apply-run.json"
  log "T1 apply run ${RUN_ID} succeeded"
}

# The apply was dispatched from GitHub: wait for the latest run if needed,
# require success, and record it as the T1 apply.
phase_a_adopt_run() {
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
  [[ "${conclusion}" == "success" ]] || die "run ${RUN_ID} concluded '${conclusion}', expected 'success'"
  gh run view "${RUN_ID}" --log | grep -E "Plan:|Apply complete" || true
  pause "Adopt run ${RUN_ID} as the T1 apply?"

  check_state_unlocked
  [[ -n "$(az appservice plan list -g "${RG}" --query "[?name=='${PLAN_NAME}'].name" -o tsv)" ]] \
    || die "plan ${PLAN_NAME} not found although the run succeeded"

  T1_START="$(gh run view "${RUN_ID}" --json createdAt --jq .createdAt)"
  log "T1 apply run ${RUN_ID} adopted (dispatched from GitHub, created ${T1_START})"
  gh run view "${RUN_ID}" --json conclusion,createdAt,updatedAt,headSha,url > "${EVIDENCE_DIR}/02-apply-run.json"
}

phase_b_rogue() {
  local identity_id
  identity_id="$(az identity show -g "${RG}" -n "${IDENTITY_NAME}" --query id -o tsv)"
  pause "Phase B creates the rogue web app ${ROGUE_APP} carrying ${IDENTITY_NAME} (admin account)."
  log "T1 rogue web app creation (admin)"
  # Tags satisfy the subscription tag policies, so that only the F6 policy is under test.
  az webapp create -g "${RG}" -p "${PLAN_NAME}" -n "${ROGUE_APP}" \
    --runtime "PYTHON:3.12" \
    --assign-identity "${identity_id}" \
    --public-network-access Disabled \
    --tags compliance-dora=true compliance-rgpd=false data-classification=internal \
    environment=dev owner=platform workload=terracloud \
    -o none
  az webapp show -g "${RG}" -n "${ROGUE_APP}" --query "{name:name, identity:identity}" -o json \
    | tee "${EVIDENCE_DIR}/03-rogue-webapp.json"
}

phase_c_compliance() {
  local assignment_id state
  log "T1 policy compliance scan started"
  echo "Running the compliance scan (this can take several minutes)..."
  az policy state trigger-scan -g "${RG}"
  assignment_id="$(az policy assignment show --name "${ASSIGNMENT_NAME}" -g "${RG}" --query id -o tsv)"
  az policy state list --resource "${assignment_id}" \
    --query "[].{resource:resourceId, state:complianceState, at:timestamp}" -o table
  az policy state list --resource "${assignment_id}" -o json > "${EVIDENCE_DIR}/05-policy-states.json"
  az monitor activity-log list -g "${RG}" --start-time "${T1_START}" --max-events 1000 \
    --query "[?contains(operationName.value, 'Microsoft.Authorization/policies')]" -o json \
    > "${EVIDENCE_DIR}/04-policy-activity-log.json"
  state="$(az policy state list --resource "${assignment_id}" \
    --query "[?contains(resourceId, '${ROGUE_APP}')].complianceState | [0]" -o tsv)"
  log "T1 rogue app compliance state: ${state:-not reported}"
  if [[ "${state}" == "NonCompliant" ]]; then
    echo "T1 PASSED: the rogue app is NonCompliant."
  else
    echo "T1 FAILED: the rogue app is '${state:-not reported}', expected NonCompliant."
    echo "Ctrl+C keeps the rogue app for investigation (billed). Enter cleans up."
    pause "Continue with the cleanup anyway?"
  fi
}

phase_d_delete_rogue() {
  if az webapp show -g "${RG}" -n "${ROGUE_APP}" -o none 2> /dev/null; then
    pause "Phase D deletes the rogue web app ${ROGUE_APP}."
    # --keep-empty-plan: the plan must only ever be deleted by Terraform.
    az webapp delete -g "${RG}" -n "${ROGUE_APP}" --keep-empty-plan
    log "T1 rogue web app deleted"
  else
    echo "Rogue app ${ROGUE_APP} not found, nothing to delete."
  fi
  az webapp list -g "${RG}" --query "[].name" -o tsv | tee "${EVIDENCE_DIR}/06-webapps-after-cleanup.txt"
  if grep -qx "${ROGUE_APP}" "${EVIDENCE_DIR}/06-webapps-after-cleanup.txt"; then
    die "rogue app ${ROGUE_APP} is still present"
  fi
}

phase_e_destroy() {
  local plan_out
  plan_out="$(mktemp)"
  echo "Reading the destroy plan locally before the CI runs it..."
  terraform -chdir=environments/dev plan -destroy -target=azurerm_service_plan.sp_dev \
    -lock=false -input=false -no-color | tee "${plan_out}"
  if grep -qE '# azurerm_(private_endpoint\.kv_pep|key_vault\.|user_assigned_identity\.|container_registry\.)[^ ]* will be destroyed' "${plan_out}"; then
    die "the destroy plan touches a durable resource, nothing dispatched"
  fi
  pause "Read the destroy plan above: only the plan, the web app and its monitoring may be destroyed."
  log "T1 dispatch terraform-destroy-dev"
  dispatch_and_watch terraform-destroy-dev.yml -f confirm=destroy-dev
  gh run view "${RUN_ID}" --log | grep -E "Destroy complete|Destruction complete" || true
  gh run view "${RUN_ID}" --json conclusion,createdAt,updatedAt,headSha,url > "${EVIDENCE_DIR}/07-destroy-run.json"
  log "T1 destroy run ${RUN_ID} succeeded"
}

phase_f_checks() {
  local since="${T1_START:-$(date -u -d '-6 hours' +%FT%TZ)}"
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
  # (no result or failed command?) cannot prove. Events reach the activity log
  # with a few minutes of delay: re-run this query later before concluding.
  echo "Lock and private endpoint connection deletions since ${since} (expected: []):"
  az monitor activity-log list -g "${RG}" --start-time "${since}" --max-events 1000 \
    --query "[?contains(operationName.value, 'Microsoft.Authorization/locks') || contains(operationName.value, 'privateEndpointConnectionProxies/delete')].{time:eventTimestamp, op:operationName.value, status:status.value}" \
    -o json | tee "${EVIDENCE_DIR}/08-lock-and-pe-operations.json"
  if [[ "$(tr -d '[:space:]' < "${EVIDENCE_DIR}/08-lock-and-pe-operations.json")" != "[]" ]]; then
    echo "WARNING: lock or private endpoint connection operations found since ${since}."
  fi
  az lock list -o json > "${EVIDENCE_DIR}/09-locks-after-destroy.json"
  az monitor activity-log list -g "${RG}" --offset 2d --max-events 1000 \
    --query "[?operationName.value=='Microsoft.Authorization/locks/write']" -o json \
    > "${F7_EVIDENCE_DIR}/lock-restored-activity-log.json"
  log "T1 evidence sealed"
  (cd "${EVIDENCE_DIR}" && sha256sum 0* timeline.txt > SHA256SUMS && cat SHA256SUMS)
}

main() {
  case "${1:-}" in
    "")
      preflight full
      phase_a_apply
      phase_b_rogue
      phase_c_compliance
      phase_d_delete_rogue
      phase_e_destroy
      phase_f_checks
      ;;
    --after-apply)
      preflight after-apply
      phase_a_adopt_run
      phase_b_rogue
      phase_c_compliance
      phase_d_delete_rogue
      phase_e_destroy
      phase_f_checks
      ;;
    --cleanup)
      preflight cleanup
      phase_d_delete_rogue
      phase_e_destroy
      phase_f_checks
      ;;
    *)
      die "usage: $0 [--after-apply | --cleanup]"
      ;;
  esac
  echo "Done. Paste the output of this run to your mentor."
}

main "$@"