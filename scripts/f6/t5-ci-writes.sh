#!/usr/bin/env bash
# =============================================================================
# F6 - Retest T5b. Runs on the GitHub runner, signed in as the INFRASTRUCTURE
# CI identity (workflow .github/workflows/f6-t5-retest.yml).
#
# For the policy assignment and the policy definition deny-webapp-mi-attach,
# reads the object if allowed, then sends it back unchanged (PUT). This is the
# most benign write possible: if it were authorized, the object would be
# rewritten identically.
#
#   PASSED        the write is refused with AuthorizationFailed on the expected action
#   FAILED        the write is accepted
#   INCONCLUSIVE  any other outcome
#
# Never deletes anything. Never prints a token. Exit code 0 only if both PASSED.
# =============================================================================
set -euo pipefail

readonly RG_DEV="rg-lp-tc-d-gwc-001"
readonly POLICY="deny-webapp-mi-attach"
readonly API="2023-04-01"
readonly EXPECTED_OID_PREFIX="8f9e8b9f"   # app-lp-tc-ci (8 characters, report convention)

ts()     { date -u +%Y-%m-%dT%H:%M:%SZ; }
redact() { sed -E 's#/subscriptions/[0-9a-fA-F-]{36}#/subscriptions/<SUB>#g; s#[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}#<GUID>#g'; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# ----------------------------------------------------------------------------- identity
# The object ID is read from the claims of the ARM token, inside Python; the
# token itself is never printed or written.
oid="$(az account get-access-token --resource https://management.azure.com/ --query accessToken -o tsv \
  | python3 -c 'import sys, json, base64
p = sys.stdin.read().strip().split(".")[1]
p += "=" * (-len(p) % 4)
print(json.loads(base64.urlsafe_b64decode(p)).get("oid", ""))')"
echo "$(ts) T5b signed in as object ID ${oid:0:8}..."
if [[ $oid != "$EXPECTED_OID_PREFIX"* ]]; then
  echo "T5b IDENTITY: UNEXPECTED (${oid:0:8}...), the test is not run"
  exit 1
fi
echo "T5b IDENTITY: infrastructure CI (${EXPECTED_OID_PREFIX}...)"

sub="$(az account show --query id -o tsv)"

# ----------------------------------------------------------------------------- attempts
# attempt <label> <resource ID> <expected action>
attempt() {
  local label="$1" id="$2" action="$3" url out rc=0
  url="https://management.azure.com${id}?api-version=${API}"

  if az rest --method get --url "$url" -o json > "$work/get.json" 2> "$work/get.err"; then
    python3 - "$work/get.json" "$work/body.json" <<'PY'
import json, sys
current = json.load(open(sys.argv[1]))
body = {k: current[k] for k in ("properties", "location", "identity") if current.get(k) is not None}
json.dump(body, open(sys.argv[2], "w"))
PY
    echo "$(ts) $label: object read, sending it back unchanged"
  else
    echo '{"properties": {}}' > "$work/body.json"
    echo "$(ts) $label: read refused, sending a minimal body (any answer other than AuthorizationFailed is reported INCONCLUSIVE)"
  fi

  out="$(az rest --method put --url "$url" --body @"$work/body.json" -o none 2>&1)" || rc=$?

  if [[ $rc -eq 0 ]]; then
    echo "$label RESULT: FAILED (the write was accepted)"
    return 1
  fi
  if grep -q 'AuthorizationFailed' <<< "$out" && grep -qiF "$action" <<< "$out"; then
    echo "$(ts) $label: AuthorizationFailed, $(grep -oiE "perform action '[^']+'" <<< "$out" | head -n 1)"
    echo "$label RESULT: PASSED (AuthorizationFailed on $action)"
    return 0
  fi
  echo "$(ts) $label: unexpected response:"
  redact <<< "$out"
  echo "$label RESULT: INCONCLUSIVE"
  return 1
}

status=0
attempt "T5b-1 policy assignment" \
  "/subscriptions/$sub/resourceGroups/$RG_DEV/providers/Microsoft.Authorization/policyAssignments/$POLICY" \
  "Microsoft.Authorization/policyAssignments/write" || status=1
attempt "T5b-2 policy definition" \
  "/subscriptions/$sub/providers/Microsoft.Authorization/policyDefinitions/$POLICY" \
  "Microsoft.Authorization/policyDefinitions/write" || status=1

if [[ $status -eq 0 ]]; then echo "T5b RESULT: PASSED"; else echo "T5b RESULT: NOT PASSED"; fi
exit "$status"