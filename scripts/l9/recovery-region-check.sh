#!/usr/bin/env bash
# =============================================================================
# L9 SHOULD - Read-only check of the designated recovery region
# (concentration risk assessment, decision of 2026-12-17: France Central).
#
# Checks, without creating anything, the conditions a rebuild needs there:
#   1. the region is visible to the subscription and has availability zones
#      mapped for it;
#   2. every regional resource type of the platform is offered in the region
#      by its resource provider, and the provider is registered;
#   3. the App Service plan SKU (P1v3, Linux) is offered to the subscription;
#   4. the state backend SKU (Standard_ZRS, StorageV2) carries no restriction
#      for the subscription in the region.
#
# What this does NOT prove: that a deployment succeeds. Capacity and quota are
# only proven by a deployment (ADR 0001: West Europe was visible and offered,
# and refused new deployments). Every check passing reads "necessary
# conditions met", never "deployable".
#
# Usage (from the repository root): scripts/l9/recovery-region-check.sh [region]
# Output: evidence/recovery-region-<region>-<timestamp>/ (ignored by Git), sealed.
# =============================================================================
set -euo pipefail

ts()     { date -u +%Y-%m-%dT%H:%M:%SZ; }
redact() { sed -E 's#/subscriptions/[0-9a-fA-F-]{36}#/subscriptions/<SUB>#Ig; s/([0-9a-fA-F]{8})-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/\1…/g'; }
die()    { echo "STOP: $*" >&2; exit 1; }

REGION="${1:-francecentral}"
PLAN_SKU="P1V3"
STATE_SKU="Standard_ZRS"
# Regional resource types of the platform (dependency map); global ones
# (private DNS zones, action groups, activity log alerts) are left out.
TYPES=(
  "Microsoft.Web/serverFarms"
  "Microsoft.Web/sites"
  "Microsoft.ContainerRegistry/registries"
  "Microsoft.KeyVault/vaults"
  "Microsoft.Storage/storageAccounts"
  "Microsoft.OperationalInsights/workspaces"
  "Microsoft.Insights/components"
  "Microsoft.ManagedIdentity/userAssignedIdentities"
  "Microsoft.Network/virtualNetworks"
  "Microsoft.Network/networkSecurityGroups"
  "Microsoft.Network/privateEndpoints"
)

# --- Prerequisites -----------------------------------------------------------
[[ "$(git rev-parse --show-toplevel 2>/dev/null)" == "$PWD" ]] || die "Run this script from the repository root."
for tool in az git python3 sha256sum; do
  command -v "$tool" >/dev/null || die "$tool is not installed."
done
[[ "$REGION" =~ ^[a-z0-9]+$ ]] || die "Region must be a programmatic name, for example francecentral."
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."

OUT="evidence/recovery-region-$REGION-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT/raw"
echo "$(ts) Check of $REGION started" > "$OUT/timeline.txt"

# --- Raw collection (every answer kept, an empty answer included) -----------
echo "== Collecting"
az account list-locations -o json | redact > "$OUT/raw/locations.json"
for ns in $(printf '%s\n' "${TYPES[@]}" | cut -d/ -f1 | sort -u); do
  az provider show --namespace "$ns" --query "{namespace:namespace, registrationState:registrationState, resourceTypes:resourceTypes[].{resourceType:resourceType, locations:locations}}" -o json \
    > "$OUT/raw/provider-$ns.json"
done
az appservice list-locations --sku "$PLAN_SKU" --linux-workers-enabled -o json > "$OUT/raw/appservice-$PLAN_SKU.json"
az storage sku list --query "[?name=='$STATE_SKU' && kind=='StorageV2']" -o json > "$OUT/raw/storage-sku.json"

# --- Evaluation --------------------------------------------------------------
python3 - "$OUT/raw" "$REGION" "$PLAN_SKU" "$STATE_SKU" "${TYPES[@]}" <<'PY' | tee "$OUT/result.txt"
import json, os, sys
raw, region, plan_sku, state_sku, types = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5:]
norm = lambda s: (s or "").replace(" ", "").lower()

def load(name):
    p = os.path.join(raw, name)
    txt = open(p).read().strip()
    return json.loads(txt) if txt else None   # an empty answer is kept as None

rows = []   # (check, status, detail)
locs = load("locations.json") or []
loc = next((l for l in locs if l["name"] == region), None)
if loc is None:
    rows.append(("Region visible to the subscription", "FAIL", "not listed"))
    display = region
else:
    display = loc.get("displayName") or region
    md = loc.get("metadata") or {}
    rows.append(("Region visible to the subscription", "PASS",
                 f"{display}, {md.get('regionType')}, geography group {md.get('geographyGroup')}"))
    if "availabilityZoneMappings" not in loc:
        rows.append(("Availability zones mapped for the subscription", "UNKNOWN",
                     "not returned: no zone in this region, or this CLI version does not report them"))
    else:
        zones = loc.get("availabilityZoneMappings") or []
        rows.append(("Availability zones mapped for the subscription",
                     "PASS" if len(zones) >= 2 else "FAIL", f"{len(zones)} zone(s)"))

for t in types:
    ns, rt = t.split("/", 1)
    prov = load(f"provider-{ns}.json")
    if prov is None:
        rows.append((t, "UNKNOWN", "empty answer from az provider show"))
        continue
    state = prov.get("registrationState")
    entry = next((r for r in prov.get("resourceTypes") or [] if r["resourceType"].lower() == rt.lower()), None)
    if entry is None:
        rows.append((t, "UNKNOWN", f"type not returned by the provider (provider {state})"))
        continue
    offered = any(norm(l) in (norm(display), norm(region)) for l in entry.get("locations") or [])
    ok = offered and state == "Registered"
    rows.append((t, "PASS" if ok else "FAIL", f"offered in region: {'yes' if offered else 'no'}, provider {state}"))

plans = load(f"appservice-{plan_sku}.json")
if plans is None:
    rows.append((f"App Service {plan_sku} Linux offered", "UNKNOWN", "empty answer"))
else:
    offered = any(norm(p.get("name")) in (norm(display), norm(region)) for p in plans)
    rows.append((f"App Service {plan_sku} Linux offered", "PASS" if offered else "FAIL",
                 f"{len(plans)} region(s) offer it to the subscription"))

skus = load("storage-sku.json")
if not skus:
    rows.append((f"Storage {state_sku} (StorageV2)", "UNKNOWN", "SKU not returned"))
else:
    here = [s for s in skus if region in [norm(l) for l in s.get("locations") or []]]
    if not here:
        rows.append((f"Storage {state_sku} (StorageV2)", "FAIL", "SKU not listed in the region"))
    else:
        restr = [r for s in here for r in s.get("restrictions") or []
                 if region in [norm(v) for v in r.get("values") or []]]
        rows.append((f"Storage {state_sku} (StorageV2)", "FAIL" if restr else "PASS",
                     "; ".join(r.get("reasonCode") or "restricted" for r in restr) or "no restriction for the subscription"))

w = max(len(r[0]) for r in rows)
print(f"Recovery region check: {region}\n")
for check, status, detail in rows:
    print(f"  {status:<8} {check:<{w}}  {detail}")
fails = sum(r[1] == "FAIL" for r in rows)
unknown = sum(r[1] == "UNKNOWN" for r in rows)
print()
if fails == 0 and unknown == 0:
    print("Necessary conditions met. Not proven: capacity and quota (only a deployment proves them).")
else:
    print(f"{fails} failed, {unknown} unknown: the region is NOT a usable recovery target as it stands.")
PY

echo "$(ts) Check done" >> "$OUT/timeline.txt"
( cd "$OUT" && sha256sum result.txt timeline.txt raw/* > SHA256SUMS )
chmod -R a-w "$OUT"
echo
echo "Result sealed in $OUT"