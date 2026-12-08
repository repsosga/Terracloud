#!/usr/bin/env bash
# verify-teardown.sh — post-teardown verification for the L8 purple-team exercise.
#
# READ-ONLY: makes no change in Azure or Entra ID. It only writes evidence
# files locally (full IDs inside, keep them private). Console output is masked.
#
# Usage:
#   EXPECTED_SUB=<subscription-id> CI_OBJECT_ID=<real CI SP object id> \
#   TWIN_RG=<resource group DEDICATED to the twin, expected to be GONE; optional> \
#
#   TWIN_RG is only for a group created for the twin and deleted at teardown.
#   Never set it to a durable group (e.g. the dev RG): the check would FAIL
#   because that group must exist. Twin rights on durable scopes are covered
#   by section 1, which lists every role assignment of the subscription.
#   ./verify-teardown.sh
#
# Optional overrides: TWIN_DIR, TWIN_ENV, REPO_DIR, ROLE_NAME, EVIDENCE_DIR
# Exit code: 0 = no FAIL, 1 = at least one FAIL, 2 = cannot run (context wrong).

set -uo pipefail

: "${EXPECTED_SUB:?set EXPECTED_SUB to the subscription id}"
: "${CI_OBJECT_ID:?set CI_OBJECT_ID to the real CI service principal OBJECT id}"
TWIN_DIR="${TWIN_DIR:-$HOME/projects/l8-twin}"
TWIN_ENV="${TWIN_ENV:-$TWIN_DIR/twin-ids.env}"
REPO_DIR="${REPO_DIR:-$HOME/projects/Terracloud}"
ROLE_NAME="${ROLE_NAME:-TerraCloud Terraform Dev Resource Manager}"
TWIN_RG="${TWIN_RG:-}"
TS="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="${EVIDENCE_DIR:-$HOME/projects/l8-evidence/post-teardown}/$TS"
mkdir -p "$OUT"
LOG="$OUT/verify-teardown.log"

FAILS=0
WARNS=0
GUID_RE='[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'

log()     { printf '%s\n' "$*" | tee -a "$LOG"; }
section() { log ""; log "== $* =="; }
pass()    { log "  [PASS] $*"; }
info()    { log "  [INFO] $*"; }
warn()    { log "  [WARN] $*"; WARNS=$((WARNS + 1)); }
fail()    { log "  [FAIL] $*"; FAILS=$((FAILS + 1)); }
mask()    { if [ -n "${1:-}" ]; then printf '%s…' "${1:0:8}"; else printf '<empty>'; fi; }

# Name(s) of the twin-ids.env variable(s) holding this id. Never prints values.
twin_var_for() {
  [ -n "${1:-}" ] && [ -f "$TWIN_ENV" ] || return 0
  grep -iF -- "$1" "$TWIN_ENV" | cut -d= -f1 | tr '\n' ' ' | sed 's/ $//'
}

log "verify-teardown — run $TS (UTC) — evidence in $OUT"

# ---------------------------------------------------------------------------
section "0. Tooling and Azure context"
for t in az jq git openssl sha256sum grep find; do
  command -v "$t" >/dev/null || { log "  [FAIL] missing tool: $t"; exit 2; }
done
CUR_SUB="$(az account show --query id -o tsv 2>>"$LOG")" || { log "  [FAIL] az not logged in"; exit 2; }
if [ "${CUR_SUB,,}" != "${EXPECTED_SUB,,}" ]; then
  log "  [FAIL] active subscription $(mask "$CUR_SUB") is not the expected one — every check would be on the wrong scope"
  exit 2
fi
pass "active subscription matches $(mask "$EXPECTED_SUB")"

TWIN_IDS=""
if [ -f "$TWIN_ENV" ]; then
  # Keep only twin identifiers: drop the subscription and the real CI if present.
  TWIN_IDS="$(grep -Eo "$GUID_RE" "$TWIN_ENV" | tr 'A-F' 'a-f' | sort -u \
              | grep -viF -e "$EXPECTED_SUB" -e "$CI_OBJECT_ID" || true)"
  info "$(printf '%s\n' "$TWIN_IDS" | grep -c . || true) twin GUID(s) loaded from $(basename "$TWIN_ENV")"
else
  warn "twin env file not found ($TWIN_ENV): twin matching disabled"
fi

# ---------------------------------------------------------------------------
section "1. Role assignments (orphans and twin residue)"
if ! az role assignment list --all -o json > "$OUT/role-assignments-all.json" 2>>"$LOG"; then
  fail "cannot list role assignments — section not usable"
else
  TOTAL=$(jq 'length' "$OUT/role-assignments-all.json")
  jq '[.[] | select((.principalName // "") == "")]' "$OUT/role-assignments-all.json" > "$OUT/orphans.json"
  NORPH=$(jq 'length' "$OUT/orphans.json")
  info "visible assignments: $TOTAL — unresolved principals: $NORPH"

  if [ "$TOTAL" -eq 0 ]; then
    fail "0 assignments visible: wrong scope or missing read rights — empty result is NOT proof"
  elif [ "$NORPH" -eq "$TOTAL" ]; then
    fail "every principal is unresolved: Entra lookup probably failed — result NOT usable"
  elif [ "$NORPH" -eq 0 ]; then
    pass "no orphaned role assignment"
  else
    fail "$NORPH orphaned role assignment(s) (principal deleted, rights kept)"
    for pid in $(jq -r '.[].principalId | ascii_downcase' "$OUT/orphans.json" | sort -u); do
      n=$(jq --arg p "$pid" '[.[] | select((.principalId|ascii_downcase) == $p)] | length' "$OUT/orphans.json")
      owner="UNKNOWN principal (not in twin-ids.env) — investigate before deleting"
      if [ "$pid" = "${CI_OBJECT_ID,,}" ]; then
        owner="!!! REAL CI — STOP, do not delete anything"
      else
        v="$(twin_var_for "$pid")"
        [ -n "$v" ] && owner="twin ($v)"
      fi
      info "principal $(mask "$pid"): $n assignment(s) — $owner"
      jq -r --arg p "$pid" '.[] | select((.principalId|ascii_downcase) == $p)
        | "         - \(.roleDefinitionName) @ \(.scope | sub("/subscriptions/[^/]+"; "/subscriptions/<SUB>"))"' \
        "$OUT/orphans.json" | tee -a "$LOG"
    done
  fi

  CI_N=$(jq --arg p "${CI_OBJECT_ID,,}" \
    '[.[] | select((.principalId|ascii_downcase) == $p and (.principalName // "") != "")] | length' \
    "$OUT/role-assignments-all.json")
  if [ "$CI_N" -gt 0 ]; then pass "real CI resolved, $CI_N assignment(s)"
  else warn "real CI has no resolved assignment — is CI_OBJECT_ID the SP *object* id?"; fi

  live_twin=0
  for id in $TWIN_IDS; do
    n=$(jq --arg p "$id" \
      '[.[] | select((.principalId|ascii_downcase) == $p and (.principalName // "") != "")] | length' \
      "$OUT/role-assignments-all.json")
    if [ "$n" -gt 0 ]; then
      fail "twin principal $(twin_var_for "$id") still exists AND holds $n assignment(s)"
      live_twin=1
    fi
  done
  [ -n "$TWIN_IDS" ] && [ "$live_twin" -eq 0 ] && pass "no live twin principal holds a role assignment"
fi

# ---------------------------------------------------------------------------
section "2. Twin identities still live in Entra ID"
if ! az ad sp show --id "$CI_OBJECT_ID" --query id -o tsv >/dev/null 2>>"$LOG"; then
  fail "cannot read the real CI from Microsoft Graph — absence checks would be meaningless"
elif [ -z "$TWIN_IDS" ]; then
  warn "no twin GUID loaded — cannot check"
else
  pass "Graph readable (real CI resolved) — an empty result below is meaningful"
  live=0
  for id in $TWIN_IDS; do
    a=$(az ad app list --filter "id eq '$id' or appId eq '$id'" --query "[].displayName" -o tsv 2>>"$LOG")
    s=$(az ad sp  list --filter "id eq '$id' or appId eq '$id'" --query "[].displayName" -o tsv 2>>"$LOG")
    if [ -n "$a$s" ]; then
      fail "twin object still LIVE: '${a}${s:+ / $s}' ($(twin_var_for "$id"))"
      live=1
    fi
  done
  [ "$live" -eq 0 ] && pass "no live application / service principal matches twin-ids.env"
fi

# ---------------------------------------------------------------------------
section "3. Entra recycle bin (soft-deleted = restorable with the same object id for 30 days)"
for kind in application servicePrincipal; do
  url="https://graph.microsoft.com/v1.0/directory/deletedItems/microsoft.graph.${kind}?\$select=id,appId,displayName,deletedDateTime"
  if ! az rest --method get --url "$url" -o json > "$OUT/deleted-$kind.json" 2>>"$LOG"; then
    warn "cannot read deleted ${kind}s (Graph rights?) — NOT verified"
    continue
  fi
  total=$(jq '.value | length' "$OUT/deleted-$kind.json")
  info "$total deleted $kind(s) in the recycle bin (first page only)"
  hit=0
  while IFS=$'\t' read -r id appid name when; do
    v="$(twin_var_for "$id")"
    [ -z "$v" ] && v="$(twin_var_for "$appid")"
    if [ -n "$v" ]; then
      fail "twin $kind '$name' is RESTORABLE (deleted $when) — matches $v"
      hit=1
    else
      info "other deleted $kind: '$name' (deleted $when)"
    fi
  done < <(jq -r '.value[] | [.id, (.appId // ""), (.displayName // ""), (.deletedDateTime // "")] | @tsv' "$OUT/deleted-$kind.json")
  [ "$hit" -eq 0 ] && [ -n "$TWIN_IDS" ] && pass "no twin $kind in the recycle bin"
done

# ---------------------------------------------------------------------------
section "4. Custom role '$ROLE_NAME' — state and drift vs bootstrap/"
if ! az role definition list --name "$ROLE_NAME" --custom-role-only true -o json > "$OUT/role-definition.json" 2>>"$LOG"; then
  fail "cannot read the role definition"
else
  n=$(jq 'length' "$OUT/role-definition.json")
  if [ "$n" -ne 1 ]; then
    fail "expected exactly 1 definition named '$ROLE_NAME', got $n — check name and case"
  else
    jq '[.[0].permissions[].actions[]] | sort' "$OUT/role-definition.json" > "$OUT/role-actions.azure.json"
    NACT=$(jq 'length' "$OUT/role-actions.azure.json")
    if [ "$NACT" -eq 0 ]; then
      fail "0 actions returned — the 'absent' result below would be meaningless"
    else
      NSG=$(jq 'index("Microsoft.Network/networkSecurityGroups/delete")' "$OUT/role-actions.azure.json")
      info "$NACT action(s); networkSecurityGroups/delete: $([ "$NSG" = null ] && echo ABSENT || echo present)"
      WILD=$(jq -r '.[] | select(test("\\*"))' "$OUT/role-actions.azure.json" | tr '\n' ' ')
      if [ -n "$WILD" ]; then warn "wildcard action(s) — grant more than they show: $WILD"
      else pass "no wildcard action"; fi
      NOTA=$(jq '[.[0].permissions[].notActions[]?] | length' "$OUT/role-definition.json")
      info "notActions: $NOTA"
    fi
    BOOT="$(grep -rlF --include='*.json' -- "$ROLE_NAME" "$REPO_DIR/bootstrap" 2>/dev/null | head -n 1)"
    if [ -z "$BOOT" ]; then
      warn "no bootstrap/*.json declares '$ROLE_NAME' — drift not checked"
    else
      jq '[ (.permissions // .Permissions // [ {actions: (.actions // .Actions // [])} ])[]
            | (.actions // .Actions // [])[] ] | sort' "$BOOT" > "$OUT/role-actions.bootstrap.json" 2>>"$LOG"
      if [ "$(jq 'length' "$OUT/role-actions.bootstrap.json" 2>/dev/null || echo 0)" -eq 0 ]; then
        warn "could not parse actions from ${BOOT#"$REPO_DIR"/} — drift not checked"
      elif diff -u "$OUT/role-actions.bootstrap.json" "$OUT/role-actions.azure.json" > "$OUT/role-actions.diff"; then
        pass "Azure matches ${BOOT#"$REPO_DIR"/} (no drift)"
      else
        fail "DRIFT between ${BOOT#"$REPO_DIR"/} and Azure — see role-actions.diff"
        sed 's/^/         /' "$OUT/role-actions.diff" | grep -E '^ +[+-][^+-]' | tee -a "$LOG"
      fi
    fi
  fi
fi

# ---------------------------------------------------------------------------
section "5. Who manages role definitions (Terraform or not)"
TF_HITS="$(grep -rln --exclude-dir=.terraform --include='*.tf' 'azurerm_role_definition' "$REPO_DIR" 2>/dev/null || true)"
if [ -n "$TF_HITS" ]; then
  info "azurerm_role_definition found — an apply may overwrite manual changes:"
  printf '%s\n' "$TF_HITS" | sed "s|^$REPO_DIR/|         - |" | tee -a "$LOG"
else
  pass "no azurerm_role_definition in *.tf (excluding .terraform): roles are managed outside Terraform"
fi

# ---------------------------------------------------------------------------
section "6. Twin / L8 Azure resources left behind"
if [ -n "$TWIN_RG" ]; then
  if [ "$(az group exists -n "$TWIN_RG" 2>>"$LOG")" = "true" ]; then fail "twin resource group '$TWIN_RG' still exists"
  else pass "twin resource group '$TWIN_RG' does not exist"; fi
else
  warn "TWIN_RG not set — twin resource group not checked"
fi
az group list --query "[?contains(name,'l8') || contains(name,'twin')].name" -o tsv 2>>"$LOG" > "$OUT/l8-groups.txt"
az resource list --query "[?contains(name,'l8') || contains(name,'twin')].{name:name, type:type, rg:resourceGroup}" \
  -o json 2>>"$LOG" > "$OUT/l8-resources.json"
NG=$(grep -c . "$OUT/l8-groups.txt" || true)
NR=$(jq 'length' "$OUT/l8-resources.json" 2>/dev/null || echo "?")
if [ "$NG" = 0 ] && [ "$NR" = 0 ]; then
  pass "no resource group / resource named *l8* or *twin* (name heuristic only)"
else
  warn "$NG group(s) and $NR resource(s) named *l8*/*twin*:"
  sed 's/^/         - RG /' "$OUT/l8-groups.txt" | tee -a "$LOG"
  jq -r '.[] | "         - \(.type) \(.name) (rg \(.rg))"' "$OUT/l8-resources.json" | tee -a "$LOG"
fi

# ---------------------------------------------------------------------------
section "7. Local credentials and repository hygiene"
mapfile -t KEYS < <( { grep -rlE -e '-----BEGIN ([A-Z]+ )?PRIVATE KEY-----' "$TWIN_DIR" 2>/dev/null
                       find "$TWIN_DIR" -type f \( -name '*.key' -o -name '*.pfx' -o -name '*.p12' \) 2>/dev/null; } | sort -u )
if [ "${#KEYS[@]}" -gt 0 ]; then
  fail "private key material still on disk:"
  printf '         - %s\n' "${KEYS[@]#"$TWIN_DIR"/}" | tee -a "$LOG"
else
  pass "no private key material in $(basename "$TWIN_DIR")/"
fi
while IFS= read -r crt; do
  info "certificate $(basename "$crt"): $(openssl x509 -in "$crt" -noout -enddate 2>/dev/null || echo 'unreadable')"
done < <(find "$TWIN_DIR" -type f -name '*.crt' 2>/dev/null)

NSTATE=$(find "$TWIN_DIR" -type f -name '*state*.json' 2>/dev/null | wc -l)
[ "$NSTATE" -gt 0 ] && warn "$NSTATE Terraform state copy/copies in $(basename "$TWIN_DIR")/ (plaintext attributes) — keep out of the repo"

case "$(cd "$TWIN_DIR" 2>/dev/null && pwd -P)/" in
  "$(cd "$REPO_DIR" && pwd -P)/"*) fail "$TWIN_DIR is INSIDE the repository" ;;
esac
TRACKED="$(git -C "$REPO_DIR" ls-files 2>/dev/null \
          | grep -E '(\.tfstate(\.backup)?|state[^/]*\.json|\.env|\.crt|\.key|\.pem|\.pfx|\.p12)$' || true)"
if [ -n "$TRACKED" ]; then
  fail "sensitive-looking files TRACKED by git:"
  printf '%s\n' "$TRACKED" | sed 's/^/         - /' | tee -a "$LOG"
else
  pass "no state / env / key / cert file tracked by git"
fi

# ---------------------------------------------------------------------------
section "8. Resource locks restored (name, level, scope)"
EXPECTED_LOCKS="${EXPECTED_LOCKS:-lock-lp-tc-d-gwc-kv-001=/vaults/kv-tc-d-gwc-001de4d93ee lock-lp-tc-state-gwc-001=/resourcegroups/rg-lp-tc-state-gwc-001 lock-lp-tc-d-gwc-sec-001=/resourcegroups/rg-lp-tc-d-gwc-sec-001}"
if ! az lock list -o json > "$OUT/locks.json" 2>>"$LOG"; then
  fail "cannot list locks — section not usable"
else
  for spec in $EXPECTED_LOCKS; do
    name="${spec%%=*}"; suffix="${spec#*=}"
    lvl=$(jq -r --arg n "$name" '[.[] | select(.name == $n)][0].level // "MISSING"' "$OUT/locks.json")
    scope=$(jq -r --arg n "$name" '[.[] | select(.name == $n)][0].id // "" | sub("/providers/microsoft.authorization/locks/.*$"; ""; "i")' "$OUT/locks.json")
    shown=$(printf '%s' "$scope" | sed -E 's|/subscriptions/[^/]+|/subscriptions/<SUB>|I')
    if [ "$lvl" != "CanNotDelete" ]; then
      fail "$name is $lvl — lock NOT restored"
    elif [[ "${scope,,}" != *"${suffix,,}" ]]; then
      fail "$name exists but on the WRONG scope: $shown"
    else
      pass "$name CanNotDelete on $shown"
    fi
  done
fi

# ---------------------------------------------------------------------------
section "Summary"
log "  FAIL: $FAILS   WARN: $WARNS"
if [ "$FAILS" -eq 0 ]; then log "  RESULT: teardown verified (within the limits of these checks)"
else log "  RESULT: teardown NOT clean — do not write 'environment clean' in the report"; fi
log "  Limits: subscription scope and below only; recycle bin first page only; resource name heuristic."

( cd "$OUT" && sha256sum -- * > SHA256SUMS )
echo "  Evidence + SHA256SUMS: $OUT"
[ "$FAILS" -eq 0 ]
