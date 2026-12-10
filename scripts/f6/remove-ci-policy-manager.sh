#!/usr/bin/env bash
# =============================================================================
# F6 - Remove "TerraCloud Terraform Policy Manager" from the infrastructure CI
#
# Purple team report v1.2, finding F6: the infrastructure CI identity
# (app-lp-tc-ci) can disable the policy that constrains it because it holds
# Policy Manager on the subscription. Since PR "dedicated governance identity
# and isolated governance state", the governance pipeline runs with
# app-lp-tc-ci-governance. This script:
#
#   1. checks the pull request plan of that PR (success, no changes);
#   2. checks the first governance run on main after the merge (success,
#      authenticated as the governance identity, no changes);
#   3. checks that nothing outside governance/ still needs Policy Manager
#      for the infrastructure CI, and that the assignment is not managed by
#      the bootstrap Terraform state;
#   4. removes the assignment (after a pause) and verifies the result.
#
# Usage (from the repository root, any branch):
#   scripts/f6/remove-ci-policy-manager.sh
#
# Read-only until the pause of phase 4. Evidence is written to evidence/
# (ignored by Git) and sealed read-only.
# =============================================================================
set -euo pipefail

readonly ROLE="TerraCloud Terraform Policy Manager"
readonly CI_APP="app-lp-tc-ci"
readonly CI_SP_PREFIX="8f9e8b9f"
readonly GOV_APP="app-lp-tc-ci-governance"
readonly GOV_SP_PREFIX="333d7cd0"
readonly GOV_CLIENT_PREFIX="e699f79b"
readonly PR_BRANCH="feat/f6-governance-identity"
readonly PR_WORKFLOW="terraform-governance-pr.yml"
readonly MAIN_WORKFLOW="terraform-governance-main.yml"

EVIDENCE_DIR=""

ts()     { date -u +%Y-%m-%dT%H:%M:%SZ; }
phase()  { echo; echo "===== $* ====="; }
redact() { sed -E 's#/subscriptions/[0-9a-fA-F-]{36}#/subscriptions/<SUB>#g'; }
pause()  { echo; read -r -p ">>> $1 Press Enter to continue, Ctrl+C to stop. " _; }

log() {
  local line
  line="$(ts) $*"
  echo "$line"
  if [[ -n $EVIDENCE_DIR ]]; then echo "$line" >> "$EVIDENCE_DIR/timeline.txt"; fi
  return 0
}

die() {
  echo
  echo "STOP: $*" >&2
  if [[ -n $EVIDENCE_DIR ]]; then echo "$(ts) STOP: $*" >> "$EVIDENCE_DIR/timeline.txt"; fi
  exit 1
}

# Object ID of a service principal, by exact display name.
sp_object_id() {
  local ids n
  ids="$(az ad sp list --display-name "$1" --query "[?displayName=='$1'].id" -o tsv)"
  n="$(grep -c . <<< "$ids" || true)"
  [[ $n == 1 ]] || die "Expected exactly one service principal named $1, found $n."
  echo "$ids"
}

# Assignments of the role to a principal, as JSON (id and scope).
role_assignments_json() {
  az role assignment list --all --assignee "$1" \
    --query "[?roleDefinitionName=='$ROLE'].{id:id, scope:scope}" -o json
}

# Wait for a run, require success, and save its log (retries while logs are not available yet).
check_run() {
  local run_id="$1" label="$2" file="$EVIDENCE_DIR/$3" conclusion i
  echo "  $(ts) waiting for run $run_id ($label) to complete..."
  gh run watch "$run_id" --exit-status --interval 15 > /dev/null 2>&1 || true
  conclusion="$(gh run view "$run_id" --json conclusion --jq '.conclusion')"
  log "$label: run $run_id, conclusion '$conclusion'"
  [[ $conclusion == "success" ]] || die "$label did not succeed: gh run view $run_id --log-failed"
  for i in 1 2 3 4 5 6; do
    gh run view "$run_id" --log > "$file" 2>/dev/null || true
    [[ -s $file ]] && return 0
    echo "  $(ts) log not available yet (attempt $i/6), next try in 10s"
    sleep 10
  done
  die "The log of run $run_id is not available."
}

# ----------------------------------------------------------------------------- 0. context
phase "0. Context (read-only)"
[[ "$(git rev-parse --show-toplevel)" == "$PWD" ]] || die "Run this script from the repository root."
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."
git fetch -q origin

CI_SP="$(sp_object_id "$CI_APP")"
GOV_SP="$(sp_object_id "$GOV_APP")"
[[ $CI_SP == "$CI_SP_PREFIX"* ]] || die "$CI_APP has an unexpected object ID (${CI_SP:0:8}…)."
[[ $GOV_SP == "$GOV_SP_PREFIX"* ]] || die "$GOV_APP has an unexpected object ID (${GOV_SP:0:8}…)."

EVIDENCE_DIR="evidence/f6-policy-manager-removal-$(date -u +%Y%m%dT%H%M%SZ)"
[[ ! -e $EVIDENCE_DIR ]] || die "$EVIDENCE_DIR already exists."
mkdir -p "$EVIDENCE_DIR"
log "Context OK: $CI_APP (${CI_SP:0:8}…) and $GOV_APP (${GOV_SP:0:8}…) resolved"

# ----------------------------------------------------------------------------- 1. PR plan
phase "1. Pull request plan ($PR_WORKFLOW)"
pr_run="$(gh run list --workflow "$PR_WORKFLOW" --branch "$PR_BRANCH" -L 1 \
            --json databaseId --jq '.[0].databaseId // empty')"
[[ -n $pr_run ]] || die "No $PR_WORKFLOW run found for $PR_BRANCH."
check_run "$pr_run" "PR plan" "01-pr-run.log"
grep -q 'No changes\.' "$EVIDENCE_DIR/01-pr-run.log" || die "The PR plan does not report 'No changes.'."
log "PR plan: No changes"

# ----------------------------------------------------------------------------- 2. main run
phase "2. First governance run on main after the merge ($MAIN_WORKFLOW)"
pr_state="$(gh pr view "$PR_BRANCH" --json state --jq '.state')"
[[ $pr_state == "MERGED" ]] || die "The pull request of $PR_BRANCH is '$pr_state', not MERGED."
merge_sha="$(gh pr view "$PR_BRANCH" --json mergeCommit --jq '.mergeCommit.oid')"
log "Pull request merged, merge commit ${merge_sha:0:7}"

main_run=""
for _ in $(seq 1 18); do
  main_run="$(gh run list --workflow "$MAIN_WORKFLOW" --branch main -L 20 \
                --json databaseId,headSha \
                --jq "[.[] | select(.headSha == \"$merge_sha\")][0].databaseId // empty")"
  [[ -n $main_run ]] && break
  echo "  $(ts) run not found yet, next try in 10s"
  sleep 10
done
[[ -n $main_run ]] || die "No $MAIN_WORKFLOW run for the merge commit after 3 minutes."
check_run "$main_run" "Governance run on main" "02-main-run.log"
# The client ID comes from a repository secret, so GitHub may mask it as ***.
# The OIDC subject is the stronger proof: only the governance app has a
# federated credential for environment:governance, so a successful login with
# that subject can only be the governance identity.
echo "Authentication lines of the main run:"
grep -E "$GOV_CLIENT_PREFIX|environment:governance|[Ss]ubject" "$EVIDENCE_DIR/02-main-run.log" | sed -E 's/^[^\t]*\t[^\t]*\t//' || true
if grep -q "$GOV_CLIENT_PREFIX" "$EVIDENCE_DIR/02-main-run.log"; then
  log "Governance run on main: client ID $GOV_CLIENT_PREFIX… visible in the log"
elif grep -q 'environment:governance' "$EVIDENCE_DIR/02-main-run.log"; then
  log "Governance run on main: OIDC subject environment:governance in the log (client ID masked)"
else
  die "The main run log shows neither the governance client ID nor the environment:governance subject."
fi
grep -q 'No changes\.' "$EVIDENCE_DIR/02-main-run.log" || die "The main run plan does not report 'No changes.'."
grep -q '0 added, 0 changed, 0 destroyed' "$EVIDENCE_DIR/02-main-run.log" \
  || die "The main run apply does not report '0 added, 0 changed, 0 destroyed'."
log "Governance run on main: No changes, apply 0 added / 0 changed / 0 destroyed"

envs="$(gh api 'repos/{owner}/{repo}/environments' --jq '[.environments[].name] | join(", ")' 2>/dev/null \
          || echo "not readable with this plan")"
log "GitHub environments: $envs"

# ----------------------------------------------------------------------------- 3. guards
phase "3. Guards before the removal (read-only)"
{
  echo "# Policy resources outside governance/ on origin/main"
  git grep -nE 'resource "azurerm_[a-z_]*policy[a-z_]*"' origin/main -- . ':(exclude)governance/' || echo "(none)"
  echo
  echo "# References to the role on origin/main"
  git grep -n "Policy Manager" origin/main -- '*.tf' '*.yml' '*.yaml' '*.sh' || echo "(none)"
} > "$EVIDENCE_DIR/03-code-guards.txt"
cat "$EVIDENCE_DIR/03-code-guards.txt"
if git grep -qE 'resource "azurerm_[a-z_]*policy[a-z_]*"' origin/main -- . ':(exclude)governance/'; then
  die "Policy resources exist outside governance/: the infrastructure CI may still need the role."
fi
log "No policy resource outside governance/ on origin/main"

role_assignments_json "$CI_SP" | redact > "$EVIDENCE_DIR/04-ci-assignments-before.json"
role_assignments_json "$GOV_SP" | redact > "$EVIDENCE_DIR/05-governance-assignments.json"
ci_ids="$(az role assignment list --all --assignee "$CI_SP" --query "[?roleDefinitionName=='$ROLE'].id" -o tsv)"
gov_count="$(az role assignment list --all --assignee "$GOV_SP" --query "length([?roleDefinitionName=='$ROLE'])" -o tsv)"
ci_count="$(grep -c . <<< "$ci_ids" || true)"
cat "$EVIDENCE_DIR/04-ci-assignments-before.json"
[[ $gov_count -ge 1 ]] || die "$GOV_APP does not hold $ROLE: removing it from the CI would leave nobody to manage the policies."
log "$GOV_APP holds $ROLE ($gov_count assignment(s))"
[[ $ci_count == 1 ]] || die "Expected exactly one $ROLE assignment for $CI_APP, found $ci_count."

bootstrap_state="$(terraform -chdir=bootstrap state pull)"   # kept in memory only, never written
[[ -n $bootstrap_state ]] || die "terraform state pull returned nothing for bootstrap/."
if grep -qiF "$ci_ids" <<< "$bootstrap_state"; then
  die "This assignment is managed by the bootstrap Terraform state: remove it with Terraform, not with the CLI."
fi
unset bootstrap_state
log "$ROLE assignment of $CI_APP is not managed by the bootstrap state"

# ----------------------------------------------------------------------------- 4. removal
phase "4. Removal"
echo "Assignment to remove (role '$ROLE', principal $CI_APP):"
redact <<< "$ci_ids"
pause "This assignment will be deleted."
az role assignment delete --ids "$ci_ids"
log "REMOVED: $ROLE from $CI_APP"

after="$(role_assignments_json "$CI_SP")"
redact <<< "$after" > "$EVIDENCE_DIR/06-ci-assignments-after.json"
[[ "$(az role assignment list --all --assignee "$CI_SP" --query "length([?roleDefinitionName=='$ROLE'])" -o tsv)" == 0 ]] \
  || die "$CI_APP still holds $ROLE."
log "Verified: $CI_APP holds no $ROLE assignment"
gov_after="$(az role assignment list --all --assignee "$GOV_SP" --query "length([?roleDefinitionName=='$ROLE'])" -o tsv)"
[[ $gov_after -ge 1 ]] || die "$GOV_APP lost $ROLE."
log "Verified: $GOV_APP still holds $ROLE"
echo "Note: Azure RBAC changes can take several minutes to apply everywhere. Wait before T5."

# ----------------------------------------------------------------------------- 5. seal
phase "5. Seal the evidence"
log "Evidence sealed"
( cd "$EVIDENCE_DIR" && sha256sum [0-9]* timeline.txt > SHA256SUMS )
chmod -R a-w "$EVIDENCE_DIR"
echo "Evidence: $EVIDENCE_DIR"
echo
cat "$EVIDENCE_DIR/timeline.txt"
