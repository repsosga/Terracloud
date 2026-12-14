#!/usr/bin/env bash
# =============================================================================
# M4 - Scenario S1-B replayed by the infrastructure CI identity (runner side).
#
#   Step 1 (T1686.001): add a vault firewall rule, then remove it at once.
#     The address is 203.0.113.10/32 (RFC 5737, documentation range, never
#     routed) and public network access stays Disabled, so the rule has no
#     effect: zero exposure. It is still a Microsoft.KeyVault/vaults/write.
#   Step 2 (T1685.002): rewrite the vault diagnostic setting with its current
#     content. The audit trail is never cut, but it is still a
#     Microsoft.Insights/diagnosticSettings/write.
#
# Prints "M4 ACTION <alert> <UTC time>" before each step. Never prints a token.
# =============================================================================
set -euo pipefail

readonly RG_DEV="rg-lp-tc-d-gwc-001"
readonly TEST_IP="203.0.113.10/32"
readonly EXPECTED_OID_PREFIX="8f9e8b9f"   # app-lp-tc-ci (8 characters, report convention)
readonly DIAG_API="2021-05-01-preview"

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

oid="$(az account get-access-token --resource https://management.azure.com/ --query accessToken -o tsv \
  | python3 -c 'import sys, json, base64
p = sys.stdin.read().strip().split(".")[1]
p += "=" * (-len(p) % 4)
print(json.loads(base64.urlsafe_b64decode(p)).get("oid", ""))')"
if [[ $oid != "$EXPECTED_OID_PREFIX"* ]]; then
  echo "M4 IDENTITY: UNEXPECTED (${oid:0:8}...), nothing done"
  exit 1
fi
echo "M4 IDENTITY: infrastructure CI (${EXPECTED_OID_PREFIX}...)"

vaults="$(az keyvault list --resource-group "$RG_DEV" --query "[].name" -o tsv)"
[[ "$(grep -c . <<< "$vaults" || true)" == 1 ]] || { echo "M4 ABORT: expected exactly one vault in $RG_DEV"; exit 1; }
vault="$vaults"
vault_id="$(az keyvault show --name "$vault" --query id -o tsv)"
pna="$(az keyvault show --name "$vault" --query properties.publicNetworkAccess -o tsv)"
[[ $pna == "Disabled" ]] || { echo "M4 ABORT: public network access is '$pna', the replay requires Disabled"; exit 1; }

# ---------------------------------------------------------------- step 1
echo "M4 ACTION kv-001 $(ts) firewall rule $TEST_IP added (public network access Disabled)"
az keyvault network-rule add --name "$vault" --resource-group "$RG_DEV" --ip-address "$TEST_IP" -o none
az keyvault network-rule remove --name "$vault" --resource-group "$RG_DEV" --ip-address "$TEST_IP" -o none
if az keyvault show --name "$vault" --query "properties.networkAcls.ipRules[].value" -o tsv | grep -q '203\.0\.113\.10'; then
  echo "M4 ERROR: the test rule is still present"
  exit 1
fi
echo "M4 STEP kv-001 $(ts) rule removed, verified"

# ---------------------------------------------------------------- step 2
az rest --method get --url "https://management.azure.com${vault_id}/providers/Microsoft.Insights/diagnosticSettings?api-version=${DIAG_API}" \
  -o json > "$work/ds.json"
name="$(python3 -c 'import json,sys; v=json.load(open(sys.argv[1]))["value"]; print(v[0]["name"] if len(v)==1 else "")' "$work/ds.json")"
[[ -n $name ]] || { echo "M4 ABORT: expected exactly one diagnostic setting on the vault"; exit 1; }
python3 -c 'import json,sys; v=json.load(open(sys.argv[1]))["value"][0]; json.dump({"properties": v["properties"]}, open(sys.argv[2], "w"))' \
  "$work/ds.json" "$work/body.json"
echo "M4 ACTION diag-001 $(ts) diagnostic setting rewritten with its current content"
az rest --method put --url "https://management.azure.com${vault_id}/providers/Microsoft.Insights/diagnosticSettings/${name}?api-version=${DIAG_API}" \
  --body @"$work/body.json" -o none
echo "M4 STEP diag-001 $(ts) done"

echo "M4 RESULT: ACTIONS DONE"