#!/usr/bin/env bash
# Smoke test: checks that the Web App answers on /health after a deployment.
# Usage: scripts/smoke-test.sh [number_of_calls]
# Exit code: 0 if every call returned 200, 1 otherwise.
set -euo pipefail

readonly CALLS="${1:-10}"
readonly RG="rg-lp-tc-d-gwc-001"
readonly APP="webapp-lp-tc-d-gwc-001de4d93ee"

HOST=$(az webapp show -g "$RG" -n "$APP" --query defaultHostName -o tsv)
echo "Target: https://${HOST}/health (${CALLS} calls)"

failures=0
for i in $(seq 1 "$CALLS"); do
  result=$(curl -s -o /dev/null --max-time 10 -w "%{http_code} %{time_total}" "https://${HOST}/health" || echo "000 0")
  code="${result%% *}"
  echo "Call ${i}: HTTP ${code}, ${result#* }s"
  if [[ "$code" != "200" ]]; then
    failures=$((failures + 1))
  fi
  sleep 2
done

echo "Result: $((CALLS - failures))/${CALLS} successful calls"
if (( failures > 0 )); then
  echo "Smoke test FAILED"
  exit 1
fi
echo "Smoke test passed"