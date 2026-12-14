#!/usr/bin/env bash
# =============================================================================
# L9 - Read-only inventory of the TerraCloud dependencies (input of the
# dependency map and of the portability assessment, DORA pillar 4).
#
# Collects, without changing anything:
#   1. every Azure resource of the subscription (type, name, group, region, SKU);
#   2. the resource types declared in Terraform, per root;
#   3. the Entra ID objects of the project (applications, federated credentials);
#   4. the GitHub dependencies (workflows, actions and their versions);
#   5. the data stores and what they hold, by name only (no data, no secret value).
#
# Usage (from the repository root): scripts/l9/inventory.sh
# Output: evidence/l9-inventory-<timestamp>/ (ignored by Git), sealed read-only.
# =============================================================================
set -euo pipefail

ts()     { date -u +%Y-%m-%dT%H:%M:%SZ; }
redact() { sed -E 's#/subscriptions/[0-9a-fA-F-]{36}#/subscriptions/<SUB>#Ig; s/([0-9a-fA-F]{8})-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/\1…/g'; }
die()    { echo "STOP: $*" >&2; exit 1; }

[[ "$(git rev-parse --show-toplevel)" == "$PWD" ]] || die "Run this script from the repository root."
[[ "$(az account show --query user.type -o tsv)" == "user" ]] || die "Azure CLI is not signed in with a user account."

OUT="evidence/l9-inventory-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT"
echo "$(ts) Inventory started" > "$OUT/timeline.txt"

echo "== 1. Azure resources"
az resource list --query "[].{type:type, name:name, resourceGroup:resourceGroup, location:location, sku:sku.name, kind:kind}" -o json \
  | redact > "$OUT/01-azure-resources.json"
python3 - "$OUT/01-azure-resources.json" > "$OUT/01-azure-resources-by-type.txt" <<'PY'
import json, sys, collections
res = json.load(open(sys.argv[1]))
by = collections.defaultdict(list)
for r in res:
    by[r["type"].lower()].append(r)
for t in sorted(by):
    rows = by[t]
    print(f"{len(rows):>3}  {t}")
    for r in sorted(rows, key=lambda x: x["name"]):
        print(f"       {r['name']}  [{r['resourceGroup']}, {r['location']}, sku={r.get('sku')}]")
print(f"\n{len(res)} resources, {len(by)} types")
PY
cat "$OUT/01-azure-resources-by-type.txt"

echo "== 2. Resource types declared in Terraform"
for root in bootstrap environments/dev governance/policies; do
  [[ -d $root ]] || continue
  echo "--- $root"
  grep -rhoE '^(resource|data) "[a-z0-9_]+"' "$root" --include='*.tf' | sort | uniq -c
done | tee "$OUT/02-terraform-types.txt"

echo "== 3. Entra ID objects of the project"
az ad app list --query "[?starts_with(displayName, 'app-lp-tc')].{name:displayName, appId:appId}" -o json | redact > "$OUT/03-entra-apps.json"
python3 - "$OUT/03-entra-apps.json" <<'PY' | tee "$OUT/03-entra-apps.txt"
import json, sys
for a in json.load(open(sys.argv[1])):
    print(f"{a['name']}  (client {a['appId']})")
PY
for app in $(az ad app list --query "[?starts_with(displayName, 'app-lp-tc')].appId" -o tsv); do
  name="$(az ad app show --id "$app" --query displayName -o tsv)"
  echo "--- $name: federated credentials and secrets"
  az ad app federated-credential list --id "$app" --query "[].subject" -o tsv | redact
  echo "    password credentials: $(az ad app show --id "$app" --query 'length(passwordCredentials)' -o tsv), certificates: $(az ad app show --id "$app" --query 'length(keyCredentials)' -o tsv)"
done 2>&1 | tee -a "$OUT/03-entra-apps.txt"

echo "== 4. GitHub dependencies"
{
  echo "--- workflows"
  ls .github/workflows/
  echo "--- actions used"
  grep -rhoE 'uses: [^ ]+' .github/workflows/ | sort | uniq -c
} | tee "$OUT/04-github.txt"

echo "== 5. Data stores (names only)"
{
  for sa in $(az storage account list --query "[].name" -o tsv); do
    echo "--- storage account $sa: containers"
    az storage container-rm list --storage-account "$sa" --query "[].name" -o tsv 2>&1
  done
  for acr in $(az acr list --query "[].name" -o tsv); do
    echo "--- container registry $acr: repositories"
    az acr repository list --name "$acr" -o tsv 2>&1 || echo "    (not readable with this account)"
  done
  for kv in $(az keyvault list --query "[].name" -o tsv); do
    echo "--- key vault $kv: secret names (no values)"
    az keyvault secret list --vault-name "$kv" --query "[].name" -o tsv 2>&1 \
      || echo "    (not readable: public network access disabled or no data role; an admin session is needed)"
  done
  for ws in $(az monitor log-analytics workspace list --query "[].name" -o tsv); do
    echo "--- log analytics workspace $ws: retention $(az monitor log-analytics workspace list --query "[?name=='$ws'].retentionInDays | [0]" -o tsv) days"
  done
} | redact | tee "$OUT/05-data-stores.txt"

echo "$(ts) Inventory done" >> "$OUT/timeline.txt"
( cd "$OUT" && sha256sum [0-9]* timeline.txt > SHA256SUMS )
chmod -R a-w "$OUT"
echo
echo "Inventory sealed in $OUT"