#!/usr/bin/env bash
# =============================================================================
# L9 SHOULD - Read-only facts for the concentration risk assessment
# (DORA Art. 29, "what happens if the region becomes unavailable?").
#
# Collects, without changing anything:
#   1. the region of every resource group and of every resource;
#   2. the zone and region redundancy of each data store and of the compute:
#      storage accounts, App Service plans, Log Analytics workspaces
#      (registry and vault redundancy is not configurable: see the assessment);
#   3. the redundancy settings declared in Terraform;
#   4. every reference to the region in the repository (code, names, policies);
#   5. the location parameters of the Azure Policy assignments;
#   6. the European regions visible to the subscription, with their pair.
#      Visible does not mean deployable (ADR 0001: West Europe was visible
#      and refused new deployments).
#
# Usage (from the repository root): scripts/l9/concentration-facts.sh
# Output: evidence/concentration-facts-<timestamp>/ (ignored by Git), sealed.
# =============================================================================
set -euo pipefail

ts()     { date -u +%Y-%m-%dT%H:%M:%SZ; }
redact() { sed -E 's#/subscriptions/[0-9a-fA-F-]{36}#/subscriptions/<SUB>#Ig; s/([0-9a-fA-F]{8})-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/\1…/g'; }
die()    { echo "STOP: $*" >&2; exit 1; }

REGION="germanywestcentral"
REGION_CODE="gwc"
LAW_API="2025-02-01"   # first API version with properties.replication

# --- Prerequisites -----------------------------------------------------------
[[ "$(git rev-parse --show-toplevel 2>/dev/null)" == "$PWD" ]] || die "Run this script from the repository root."
for tool in az git python3 sha256sum; do
  command -v "$tool" >/dev/null || die "$tool is not installed."
done
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."

OUT="evidence/concentration-facts-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT"
echo "$(ts) Collection started" > "$OUT/timeline.txt"

# --- 1. Regions of the resource groups and resources -------------------------
echo "== 1. Regions"
az group list --query "[].{name:name, location:location}" -o json | redact > "$OUT/01-groups.json"
az resource list --query "[].{id:id, type:type, name:name, resourceGroup:resourceGroup, location:location, sku:sku.name, zones:zones}" -o json \
  | redact > "$OUT/01-resources.json"
python3 - "$OUT/01-groups.json" "$OUT/01-resources.json" <<'PY' | tee "$OUT/01-regions.txt"
import json, sys, collections
groups = json.load(open(sys.argv[1]))
res = json.load(open(sys.argv[2]))
print("Resource groups (the group's region holds its metadata):")
for g in sorted(groups, key=lambda g: g["name"]):
    print(f"  {g['name']:<40} {g['location']}")
by = collections.Counter(r["location"] for r in res)
print(f"\nResources by region ({len(res)} resources):")
for loc, n in by.most_common():
    print(f"  {n:>3}  {loc}")
zonal = [r for r in res if r.get("zones")]
print(f"\nResources pinned to a zone: {len(zonal)}")
for r in zonal:
    print(f"  {r['name']} ({r['type']}): zones {r['zones']}")
PY

# --- 2. Redundancy of the data stores and of the compute ---------------------
echo "== 2. Redundancy"
az storage account list --query "[].{name:name, location:location, sku:sku.name, primaryLocation:primaryLocation, secondaryLocation:secondaryLocation}" -o json \
  > "$OUT/02-storage.json"
az appservice plan list --query "[].{name:name, location:location, sku:sku.name, capacity:sku.capacity, zoneRedundant:zoneRedundant}" -o json \
  > "$OUT/02-plans.json"
: > "$OUT/02-workspaces.jsonl"
for id in $(az resource list --resource-type Microsoft.OperationalInsights/workspaces --query "[].id" -o tsv); do
  # A null replication prints nothing: the line is written whatever the answer.
  repl="$(az resource show --ids "$id" --api-version "$LAW_API" --query "properties.replication" -o json)"
  python3 -c 'import json,sys; print(json.dumps({"id": sys.argv[1], "replication": json.loads(sys.argv[2]) if sys.argv[2].strip() else None}))' \
    "$id" "$repl" | redact >> "$OUT/02-workspaces.jsonl"
done
python3 - "$OUT/02-storage.json" "$OUT/02-plans.json" "$OUT/02-workspaces.jsonl" "$LAW_API" <<'PY' | tee "$OUT/02-redundancy.txt"
import json, sys
storage = json.load(open(sys.argv[1]))
plans = json.load(open(sys.argv[2]))
wss = [json.loads(l) for l in open(sys.argv[3]) if l.strip()]
api = sys.argv[4]
print("Storage accounts:")
for s in storage:
    print(f"  {s['name']:<28} {s['location']:<20} sku={s['sku']:<14} secondary={s.get('secondaryLocation') or 'none'}")
print("\nApp Service plans:")
if not plans:
    print("  none deployed (the ephemeral layer is destroyed): see section 3 for the declared settings")
for p in plans:
    print(f"  {p['name']:<28} {p['location']:<20} sku={p['sku']} instances={p['capacity']} zoneRedundant={p['zoneRedundant']}")
print(f"\nLog Analytics workspaces (properties.replication, API {api}):")
for w in wss:
    name = w["id"].rsplit("/", 1)[-1]
    r = w["replication"]
    print(f"  {name:<28} " + (json.dumps(r) if r is not None else "property absent: replication never enabled"))
PY

# --- 3. Redundancy settings declared in Terraform -----------------------------
echo "== 3. Redundancy settings declared in Terraform"
git grep -n -E '(zone_balancing_enabled|zone_redundan|worker_count|account_replication_type|sku_name|"zones"|zones +=)' \
  -- '*.tf' '*.tfvars.example' 2>/dev/null | tee "$OUT/03-terraform-redundancy.txt" || echo "  (no match)" | tee "$OUT/03-terraform-redundancy.txt"

# --- 4. References to the region in the repository ---------------------------
echo "== 4. References to the region"
{
  echo "--- '$REGION' (files, occurrences)"
  git grep -c -i "$REGION" -- . ':!docs/**' ":!$0" || echo "  (none outside docs/)"
  echo "--- '-$REGION_CODE-' or '$REGION_CODE' in names (files, occurrences)"
  git grep -c -E -e "-${REGION_CODE}-|${REGION_CODE}[0-9]{3}" -- . ':!docs/**' ":!$0" || echo "  (none outside docs/)"
  echo "--- variables and defaults holding a location"
  git grep -n -E '(variable +"location"|location *= *"|default *= *"'"$REGION"'")' -- '*.tf' || echo "  (none)"
} | tee "$OUT/04-region-references.txt"

# --- 5. Location parameters of the policy assignments ------------------------
echo "== 5. Policy assignments with a location parameter"
az policy assignment list --disable-scope-strict-match \
  --query "[].{name:name, displayName:displayName, scope:scope, parameters:parameters}" -o json | redact > "$OUT/05-policy-assignments.json"
python3 - "$OUT/05-policy-assignments.json" <<'PY' | tee "$OUT/05-policy-locations.txt"
import json, sys
found = 0
for a in json.load(open(sys.argv[1])):
    for k, v in (a.get("parameters") or {}).items():
        if "location" in k.lower() or "region" in k.lower():
            found += 1
            print(f"  {a.get('displayName') or a['name']}  [{a['scope']}]  {k} = {json.dumps(v.get('value') if isinstance(v, dict) else v)}")
print(f"{found} location parameter(s) found")
PY
{
  # JSON ("field": "location") and HCL (field = "location") forms, and the usual names of the rule.
  echo "--- policy definitions in the repository testing the location"
  git grep -n -i -E 'field"?[[:space:]]*[:=][[:space:]]*"location"|allowed[-_ ]?locations|listOfAllowedLocations' -- governance/ || echo "  (none)"
} | tee -a "$OUT/05-policy-locations.txt"
az policy definition list --query "[?policyType=='Custom'].{name:name, displayName:displayName, rule:policyRule, parameters:parameters}" -o json \
  > "$OUT/05-custom-definitions.json"
python3 - "$OUT/05-custom-definitions.json" <<'PY' | tee -a "$OUT/05-policy-locations.txt"
import json, sys
def tests_location(node):
    if isinstance(node, dict):
        if str(node.get("field", "")).lower() == "location":
            return True
        return any(tests_location(v) for v in node.values())
    if isinstance(node, list):
        return any(tests_location(v) for v in node)
    return False
defs = json.load(open(sys.argv[1]))
hits = [d for d in defs if tests_location(d.get("rule") or {})]
print("--- custom policy definitions in Azure whose rule tests the location")
for d in hits:
    effect = ((d.get("rule") or {}).get("then") or {}).get("effect")
    default = ((d.get("parameters") or {}).get("effect") or {}).get("defaultValue")
    print(f"  {d.get('displayName') or d['name']}  effect={effect}" + (f" (default {default})" if default else ""))
print(f"{len(hits)} custom definition(s) testing the location (the effect of each assignment is in 05-policy-assignments.json)")
PY

# --- 6. European regions visible to the subscription -------------------------
echo "== 6. European regions visible to the subscription"
az account list-locations --query "[?metadata.regionType=='Physical'].{name:name, geographyGroup:metadata.geographyGroup, paired:metadata.pairedRegion[0].name}" -o json \
  > "$OUT/06-locations.json"
python3 - "$OUT/06-locations.json" "$REGION" <<'PY' | tee "$OUT/06-regions.txt"
import json, sys
locs = json.load(open(sys.argv[1]))
region = sys.argv[2]
eu = sorted((l for l in locs if l.get("geographyGroup") == "Europe"), key=lambda l: l["name"])
print(f"{len(eu)} European physical regions visible (visible is not deployable):")
for l in eu:
    mark = "  <- primary" if l["name"] == region else ""
    print(f"  {l['name']:<22} paired={l.get('paired') or 'none'}{mark}")
pair = next((l.get("paired") for l in locs if l["name"] == region), None)
print(f"\nPair of {region} as reported by the subscription: {pair or 'none reported'}")
PY

echo "$(ts) Collection done" >> "$OUT/timeline.txt"
( cd "$OUT" && sha256sum [0-9]* timeline.txt > SHA256SUMS )
chmod -R a-w "$OUT"
echo
echo "Facts sealed in $OUT"