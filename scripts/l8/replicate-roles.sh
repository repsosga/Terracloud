#!/usr/bin/env bash
# L8: copies every direct role assignment of the CI service principal (app-lp-tc-ci) to the twin's principal, same role and scope; conditions are not copied (purple team finding F1).
set -euo pipefail

KEY_DIR="$HOME/projects/l8-twin"
source "$KEY_DIR/twin-ids.env"        # TWIN_APP_ID, TWIN_SP_OBJ
CI_SP_NAME="app-lp-tc-ci"
# object ID of the CI service principal, resolved by its exact display name
CI_SP_OBJ=$(az ad sp list --filter "displayName eq '$CI_SP_NAME'" --query "[].id" -o tsv)
[ "$(printf '%s\n' "$CI_SP_OBJ" | grep -c .)" -eq 1 ] || { echo "ABORT: expected exactly one service principal named $CI_SP_NAME"; exit 1; }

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