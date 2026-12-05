#!/usr/bin/env bash
# KILL SWITCH — best-effort : on tente TOUTES les actions, même si l'une échoue.
# Usage: ./kill-switch.sh [run-id]
set -uo pipefail          # PAS de -e (voir plus bas)

KEY_DIR="$HOME/projects/l8-twin"
source "$KEY_DIR/twin-ids.env"           # TWIN_APP_ID, TWIN_SP_OBJ
DESTROY_WORKFLOW="terraform-destroy-dev.yml"                    # (1) nom du workflow de destruction

echo "== KILL SWITCH $(date -u +%FT%TZ) =="

# 1) Bloquer les NOUVEAUX jetons de la jumelle
echo "[1] Disable twin SP..."
az ad sp update --id "$TWIN_APP_ID" --set accountEnabled=false \
  && echo "  OK" || echo "  FAILED"

# 2) Couper ce que les jetons EXISTANTS permettent : retirer tous ses rôles
echo "[2] Remove twin role assignments..."
ids=$(az role assignment list --assignee "$TWIN_SP_OBJ" --all --query "[].id" -o tsv)
if [ -n "$ids" ]; then
  echo "$ids" | xargs -r -n1 az role assignment delete --ids \
    && echo "  OK" || echo "  PARTIAL/FAILED"
else
  echo "  none"
fi

# 3) Annuler le pipeline de destruction en cours (S2), si présent
echo "[3] Cancel in-progress destroy run..."
RUN_ID="${1:-}"
[ -z "$RUN_ID" ] && RUN_ID=$(gh run list --workflow "$DESTROY_WORKFLOW" \
  --status in_progress --json databaseId -q '.[0].databaseId' 2>/dev/null)
if [ -n "$RUN_ID" ]; then
  gh run cancel "$RUN_ID" && echo "  cancelled $RUN_ID" || echo "  FAILED $RUN_ID"
else
  echo "  no in-progress run"
fi

echo "== Done. Capture evidence (§8) BEFORE teardown (§4). =="