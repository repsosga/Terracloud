#!/usr/bin/env bash
# L8: compares the role assignments (role and scope) of the CI and twin principals, read-only; conditions are not compared (purple team finding F1).
set -euo pipefail
KEY_DIR="$HOME/projects/l8-twin"
source "$KEY_DIR/twin-ids.env"
CI_SP_NAME="app-lp-tc-ci"
CI_SP_OBJ=$(az ad sp list --filter "displayName eq '$CI_SP_NAME'" --query "[].id" -o tsv)
[ "$(printf '%s\n' "$CI_SP_OBJ" | grep -c .)" -eq 1 ] || { echo "ABORT: expected exactly one service principal named $CI_SP_NAME"; exit 1; }

for who in "CI:$CI_SP_OBJ" "TWIN:$TWIN_SP_OBJ"; do
  name=${who%%:*}; id=${who##*:}
  az role assignment list --assignee "$id" --all \
    --query "sort_by([].{r:roleDefinitionName,s:scope},&s)" -o json > "$KEY_DIR/${name}.json"
  [ "$(jq 'length' "$KEY_DIR/${name}.json")" -gt 0 ] || { echo "ABORT: $name vide"; exit 1; }
done

if diff <(jq -S . "$KEY_DIR/CI.json") <(jq -S . "$KEY_DIR/TWIN.json") >/dev/null; then
  echo "EQUIVALENT — listes identiques ✅"
else
  echo "DIFFÉRENCE — à investiguer ❌"; diff <(jq -S . "$KEY_DIR/CI.json") <(jq -S . "$KEY_DIR/TWIN.json")
fi