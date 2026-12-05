#!/usr/bin/env bash
set -euo pipefail

KEY_DIR="$HOME/projects/l8-twin"
source "$KEY_DIR/twin-ids.env"        # TWIN_APP_ID, TWIN_SP_OBJ
CI_SP_OBJ="8f9e8b9f-b330-4b68-8ad8-b33aae4e97fb"   # object ID du SP de la CI

# Lire les attributions DIRECTES de la CI, chacune à son vrai scope
az role assignment list --assignee "$CI_SP_OBJ" --all \
  --query "[].{role:roleDefinitionName, scope:scope}" -o json > "$KEY_DIR/ci-roles.json"

# Garde-fou : une liste vide n'est pas une absence, c'est un abandon
count=$(jq 'length' "$KEY_DIR/ci-roles.json")
[ "$count" -gt 0 ] || { echo "ABORT: 0 assignment lu sur la CI"; exit 1; }
echo "CI: $count attributions à répliquer"

# Répliquer chacune sur le PRINCIPAL de la jumelle
jq -c '.[]' "$KEY_DIR/ci-roles.json" | while read -r a; do
  role=$(jq -r '.role'  <<<"$a")
  scope=$(jq -r '.scope' <<<"$a")
  az role assignment create \
    --assignee-object-id "$TWIN_SP_OBJ" \
    --assignee-principal-type ServicePrincipal \
    --role "$role" --scope "$scope"
done