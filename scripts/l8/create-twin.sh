#!/usr/bin/env bash
# L8: creates the twin application and service principal (app-lp-tc-l8-twin) with a 24-hour self-signed certificate, and saves their IDs outside the repository.
set -euo pipefail

# --- Config ---
TWIN_APP_NAME="app-lp-tc-l8-twin"
TENANT_ID=$(az account show --query tenantId -o tsv)   # tenant of the signed-in account
: "${TENANT_ID:?az account show returned no tenant ID: run az login first}"
KEY_DIR="$HOME/projects/l8-twin"
CERT_DAYS=1            # 24 h

mkdir -p "$KEY_DIR"
KEY="$KEY_DIR/twin.key"; CRT="$KEY_DIR/twin.crt"; PEM="$KEY_DIR/twin.pem"

# 1) App registration + service principal
APP_ID=$(az ad app create --display-name "$TWIN_APP_NAME" --query appId -o tsv)
az ad sp create --id "$APP_ID" >/dev/null
SP_OBJ=$(az ad sp show --id "$APP_ID" --query id -o tsv)

# 2) Certificat autosigné, 24 h, clé en clair protégée par les droits fichier
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$KEY" -out "$CRT" -days "$CERT_DAYS" \
  -subj "/CN=$TWIN_APP_NAME"
chmod 600 "$KEY"
cat "$KEY" "$CRT" > "$PEM"      # az login attend clé+cert dans un seul PEM
chmod 600 "$PEM"

# 3) Attacher la partie PUBLIQUE à l'app
az ad app credential reset --id "$APP_ID" --cert @"$CRT" --append >/dev/null

# 4) Mémoriser les IDs pour les scripts suivants (hors dépôt)
printf 'TWIN_APP_ID=%s\nTWIN_SP_OBJ=%s\n' "$APP_ID" "$SP_OBJ" > "$KEY_DIR/twin-ids.env"

echo "Twin ready: appId=$APP_ID sp=$SP_OBJ"
echo "Login: az login --service-principal -u $APP_ID -p $PEM --tenant $TENANT_ID"