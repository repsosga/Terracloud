# Runbook - Create or update a Key Vault secret

## Purpose

Use this runbook to create or update a secret in a TerraCloud Key Vault.
Secrets are never created by Terraform: their values would be stored in plain text
in the Terraform state, and the CI pipeline would need write access to secrets.
Only an administrator creates secrets, using temporary access that is removed afterwards.

## Steps 

### 1. Grant yourself temporary write access
```bash
 az role assignment create \
  --assignee-object-id $(az ad signed-in-user show --query id -o tsv) \
  --assignee-principal-type User \
  --role "Key Vault Secrets Officer" \
  --scope $(az keyvault show --name <KEY_VAULT_NAME> --query id -o tsv)
```
### 2. Wait for role propagation

Azure RBAC changes can take a few minutes to propagate.
Wait 2 to 5 minutes before the next step. A `Forbidden` error at step 3
usually means the role has not propagated yet: wait and retry.

### 3. Create or update the secret
```bash
az keyvault secret set \
  --vault-name <KEY_VAULT_NAME> \
  --name <SECRET_NAME> \
  --value "$(openssl rand -base64 32)" \
  -o none
```
### 4. Remove the temporary access
```bash
az role assignment delete \
  --assignee $(az ad signed-in-user show --query id -o tsv) \
  --role "Key Vault Secrets Officer" \
  --scope $(az keyvault show --name <KEY_VAULT_NAME> --query id -o tsv)
```