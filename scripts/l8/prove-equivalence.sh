#!/usr/bin/env bash
set -euo pipefail
KEY_DIR="$HOME/projects/l8-twin"
source "$KEY_DIR/twin-ids.env"
CI_SP_OBJ="8f9e8b9f-b330-4b68-8ad8-b33aae4e97fb"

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