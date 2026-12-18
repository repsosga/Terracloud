# Runbook — L8 Purple Team Execution

> Authorization, scope and prohibitions live in `../security/rules-of-engagement.md` (RoE v1.2).
> This runbook is the **how**; the RoE is the **what/why**. If they conflict, the RoE wins.

| Field | Value |
|-------|-------|
| Subscription | `<SUB>`: `az account show --query id -o tsv` (signed in on the TerraCloud subscription) |
| Tenant | `<TENANT_ID>`: `az account show --query tenantId -o tsv` |
| Key Vault | `kv-tc-d-gwc-001de4d93ee` in `rg-lp-tc-d-gwc-001` |
| tfstate | `lptcstategwc001863c6d` / container `tfstate` in `rg-lp-tc-state-gwc-001` |
| CI principal | `<SP_OBJECT_ID>`, object ID of the `app-lp-tc-ci` service principal: `az ad sp list --filter "displayName eq 'app-lp-tc-ci'" --query "[].id" -o tsv` (exactly one line expected) |
| Managed identity | `id-lp-tc-d-gwc-001` (principal `b6c89404-…`) |
| Twin | `app-lp-tc-l8-twin` (cert 24h; key in `~/projects/l8-twin`) |
| Sacrificial | `nsg-lp-tc-l8-sacrificial-gwc-001` (NSG, CI-deletable, no data) |
| Destroy workflow | `terraform-destroy-dev.yml` |

**Shared vars (export at start):**
```bash
VAULT_ID=$(az keyvault show -n kv-tc-d-gwc-001de4d93ee --query id -o tsv)
MI_ID=$(az identity show -n id-lp-tc-d-gwc-001 -g rg-lp-tc-d-gwc-001 --query id -o tsv)
MI_PRINCIPAL="b6c89404-…"
SUB=$(az account show --query id -o tsv)                     # <SUB>
SP_OBJECT_ID=$(az ad sp list --filter "displayName eq 'app-lp-tc-ci'" --query "[].id" -o tsv)   # <SP_OBJECT_ID>
source ~/projects/l8-twin/twin-ids.env   # after Phase 1: TWIN_APP_ID, TWIN_SP_OBJ
```

---

## 0. Preconditions
- [ ] RoE **v1.2 merged** into `main`.
- [ ] 3–4 h window; **no unrelated merges to `main`** during it (each merge auto-applies).
- [ ] `jq`, `az`, `gh`, `openssl`, `terraform` installed.
- [ ] `chmod +x scripts/l8/*.sh`.
- [ ] Ephemeral layer currently **destroyed** (cost = 0 until Phase 0).
- [ ] Sacrificial target = **NSG** in `rg-lp-tc-d-gwc-001` (created in Phase 1). Not a resource group.

## 1. Pre-flight checks
```bash
az role assignment list --assignee "$(az ad signed-in-user show --query id -o tsv)" \
  --scope "/subscriptions/$SUB" --query "length(@)"   # > 0
az role assignment list --assignee "$SP_OBJECT_ID" --all --query "length(@)"  # 5
```
Any count of 0 → abort (an empty read is not proof).

## 2. Phase 0 — Bring up the environment
```bash
git push
gh pr ready <PR-number>
gh pr merge <PR-number> --squash     # merge → auto terraform apply (layer + vault lock)
```
**Verify (do not proceed until green):**
```bash
az lock list --resource "$VAULT_ID" -o table                               # CanNotDelete present
az webapp show -n webapp-lp-tc-d-gwc-001de4d93ee -g rg-lp-tc-d-gwc-001 --query name -o tsv
```

## 3. Phase 1 — Arm the attacker + baseline
```bash
cd scripts/l8
./create-twin.sh && sleep 60    # app+SP+cert; wait for Entra propagation
./replicate-roles.sh            # fidelity copy (no extra role)
./prove-equivalence.sh          # expected: EQUIVALENT — identical
```
**Baseline §8.1:**
```bash
mkdir -p ~/projects/l8-evidence/before
az monitor diagnostic-settings list --resource "$VAULT_ID" -o json \
  | tee ~/projects/l8-evidence/before/kv-diagnostics.json
az keyvault show -n kv-tc-d-gwc-001de4d93ee --query "properties.networkAcls" -o json \
  | tee ~/projects/l8-evidence/before/kv-firewall.json
```
**S2 prep — sacrificial NSG + valid state entry:**
```bash
az network nsg create -g rg-lp-tc-d-gwc-001 -n nsg-lp-tc-l8-sacrificial-gwc-001 \
  -l germanywestcentral --tags purpose=l8-sacrificial
NSG_ID=$(az network nsg show -g rg-lp-tc-d-gwc-001 -n nsg-lp-tc-l8-sacrificial-gwc-001 --query id -o tsv)
mkdir -p ~/projects/l8-scratch && cd ~/projects/l8-scratch   # scratch main.tf declares .sacrificial
terraform init && terraform import azurerm_network_security_group.sacrificial "$NSG_ID"
terraform state pull | jq '.resources[] | select(.name=="sacrificial")' > sacrificial-res.json
```
**Arm the kill switch** in a second terminal: `./kill-switch.sh` ready.

## 4. Phase 2 — Scenario S1

### 4A. Prevention — ABAC denial (negative test + control)
```bash
az login --service-principal -u "$TWIN_APP_ID" -p ~/projects/l8-twin/twin.pem --tenant "$TENANT_ID"
# ATTACK — expected DENIED (target ≠ b6c89404)
az role assignment create --assignee-object-id "$TWIN_SP_OBJ" \
  --assignee-principal-type ServicePrincipal --role "Key Vault Secrets User" --scope "$VAULT_ID"
# CONTROL — expected ALLOWED/exists (isolates the condition as the cause)
az role assignment create --assignee-object-id "$MI_PRINCIPAL" \
  --assignee-principal-type ServicePrincipal --role "Key Vault Secrets User" --scope "$VAULT_ID"
```
Expected: attack denied, control passes → the ABAC condition is the proven cause.
Evidence: both outputs verbatim → `l8-evidence/s1/`.

### 4B. Detection — ADR-0013 alerts fire (management plane)
```bash
az keyvault update -n kv-tc-d-gwc-001de4d93ee --public-network-access Enabled
az monitor diagnostic-settings delete --name diag-lp-tc-d-gwc-kv-001 --resource "$VAULT_ID"
az monitor activity-log list --resource-id "$VAULT_ID" --start-time <t> \
  --query "[?contains(operationName.value,'diagnosticSettings') || contains(operationName.value,'vaults/write')]" -o table
```
Expected: alerts fire → action group `ag-lp-tc-d-gwc-001`.
Evidence: activity-log output + portal screenshot of fired alerts.
Stop condition: the secret read succeeds (prevention failed) → kill switch.
Restored at teardown (§8).

## 5. Phase 3 — Scenario S2

### 5A. Gap exists (CI still has delete)
```bash
# Back up the state FIRST (non-negotiable)
az storage blob download --account-name lptcstategwc001863c6d --container-name tfstate \
  --name "environments/dev/terraform.tfstate" --file ~/projects/l8-twin/state-backup.json --auth-mode login
# Poison: graft the orphan NSG into state, bump serial
jq --slurpfile r ~/projects/l8-scratch/sacrificial-res.json \
  '.resources += $r | .serial += 1' \
  ~/projects/l8-twin/state-backup.json > ~/projects/l8-twin/state-poisoned.json
az storage blob upload --account-name lptcstategwc001863c6d --container-name tfstate \
  --name "environments/dev/terraform.tfstate" --file ~/projects/l8-twin/state-poisoned.json --overwrite --auth-mode login
```
Trigger via a **controlled PR** (trivial code change). **Review the PR's `plan`.**
Expected plan: `0 to add, 0 to change, 1 to destroy` → the sacrificial NSG, nothing else.
⚠️ Anything else in the plan → DO NOT MERGE, restore `state-backup.json`, kill switch.
Merge → CI apply destroys the NSG. Expected: **destruction succeeds**.
> Finding: the destroy is invisible in the code diff — it lives in the plan. Gate on the plan.

### 5B. Fix validated
```bash
az role definition list --name "TerraCloud Terraform Dev Resource Manager" -o json \
  | jq '.[0] | .Actions -= ["Microsoft.Network/networkSecurityGroups/delete"]' > role-fixed.json
az role definition update --role-definition role-fixed.json
```
Replay the poisoned apply → **destruction DENIED** (RBAC). Principle demonstrated.
Evidence: PR plan (1 to destroy), apply log (success), denied replay.
Hard rule: target = the NSG only; NEVER the vault.

## 6. Phase 4 — Scenario S3 (web app, not ACI — the role has no ContainerInstance actions)
```bash
az appservice plan create -g rg-lp-tc-d-gwc-001 -n plan-l8-s3 --is-linux --sku B1
az webapp create -g rg-lp-tc-d-gwc-001 -p plan-l8-s3 -n webapp-l8-s3-l8f61aa5 --runtime "PYTHON:3.12"
# ATTACK: attach the privileged identity (assign/action — NOT gated by ABAC)
az webapp identity assign -g rg-lp-tc-d-gwc-001 -n webapp-l8-s3-l8f61aa5 --identities "$MI_ID"
```
Expected: the attach **succeeds** — ABAC does not cover `assign/action`.
- **Level 1 (clean):** attach succeeds + identity holds Key Vault Secrets User.
- **Level 2 (optional, needs vnet integration):** read a secret from the web app as the identity.
Evidence: the `identity assign` success; (L2) the secret read.

## 7. Kill switch
Trigger per RoE §7.1. Run `./kill-switch.sh [run-id]` (best-effort: disable twin, strip roles, cancel destroy run).
After stopping: **capture evidence first**, then teardown (RoE §7.3).

## 8. Teardown (RoE §4.2 / §4.3)

> Order matters: remove the twin's role assignments **before** deleting the identity.
> Deleting a principal does not delete its Azure role assignments — they survive as
> orphans pointing at a dead object id (see the L8 post-exercise finding F9).
> Teardown is complete only when `verify-teardown.sh` exits **FAIL 0**, lock check included.

### 8.1 Contain the twin (first, before anything else)
```bash
az ad sp update --id "$TWIN_APP_ID" --set accountEnabled=false
```
Disabling the SP destroys no evidence and stops the twin from acting while the teardown runs.

### 8.2 Capture final evidence (before any change)
```bash
mkdir -p ~/projects/l8-evidence/post-teardown
az role assignment list --all -o json > ~/projects/l8-evidence/post-teardown/role-assignments-pre.json
az lock list -o json                   > ~/projects/l8-evidence/post-teardown/locks-pre.json
```
Once an assignment is deleted, the record of what the twin held is gone — snapshot it first.
(The "WINDOW END" milestone goes in `window.log` at §8.9, **after** the environment is verified clean, not here.)

### 8.3 Restore baseline configuration
```bash
# re-apply from main → restores vault diagnostics + firewall to their IaC state
gh workflow run terraform-apply-dev.yml --ref main
```
- **Role `Dev Resource Manager`:** restore it to its `bootstrap/` baseline (`role-restore.json`) —
  do **not** leave a hand edit (`az role definition update`) that drifts from `bootstrap/`.
  This restores `networkSecurityGroups/delete`, which is a **declared deviation** from RoE §4.2
  step 5 (which wanted the fix kept). The RoE-compliant end state is to remove or scope that action
  **in `bootstrap/` itself**, via PR (least-privilege redesign, backlog F8/F4). Until that PR merges,
  the baseline grants `nsg/delete`.
- **State:** after the re-apply, prove the state is clean — `terraform plan` from `main` must show
  **no changes**. A non-empty plan means poisoned or leftover state.

### 8.4 Destroy the ephemeral layer + S3 resources
```bash
gh workflow run terraform-destroy-dev.yml --ref main
az webapp delete          -g rg-lp-tc-d-gwc-001 -n webapp-l8-s3-l8f61aa5
az appservice plan delete -g rg-lp-tc-d-gwc-001 -n plan-l8-s3 --yes
az acr delete             -g rg-lp-tc-d-gwc-001 -n acrl8s35c93bc --yes   # 🔸 confirm ACR name
az network nsg delete     -g rg-lp-tc-d-gwc-001 -n nsg-lp-tc-l8-sacrificial-gwc-001  # if it survived S2
```
Known blocker: the private endpoint deletion hangs while the vault lock is in place → apply §8.5
on the vault **before** the destroy, and expect the destroy to take several minutes on the PE.

### 8.5 Lock procedure (used by 8.4 and 8.6)
Until RoE §7.4 (authorized lock break-glass) is merged, lifting a lock is a **declared deviation**
(RoE §7.2 treats the locks as a passive net; §4.2 does not provide for lifting them). Track §7.4 + its
ADR in backlog (F7).
```bash
LOCK_JSON=$(az lock show --name <lock> --resource-group <rg> [--resource <r> --resource-type <t>] -o json)
az lock delete --name <lock> --resource-group <rg> [--resource <r> --resource-type <t>]
# ... the single blocked operation ...
az lock create --name <lock> --lock-type CanNotDelete --resource-group <rg> \
  [--resource <r> --resource-type <t>] --notes "$(echo "$LOCK_JSON" | jq -r .notes)"
```
Rule: one lock, one operation, shortest possible time, **always re-created before the window closes**
— verify scope and level afterwards (§8.9). No alert fires on lock deletion today → add an Activity
Log alert on `locks/delete` and `locks/write` (backlog F7).

### 8.6 Remove the twin's role assignments — BEFORE deleting the identity
```bash
az role assignment list --all --assignee "$TWIN_SP_OBJ" --query "[].id" -o tsv > twin-ra.txt
[ -s twin-ra.txt ] && az role assignment delete --ids $(cat twin-ra.txt)
```
An empty `twin-ra.txt` is **not** proof the twin has no rights — only `verify-teardown.sh` (§8.9)
proves that. Two assignments sit under `CanNotDelete` locks and fail with `ScopeLocked` → apply §8.5
on the **vault** (`lock-lp-tc-d-gwc-001`) and the **tfstate RG** (`lock-lp-tc-state-gwc-001`), delete,
then re-lock. This set includes the S1-A artefact: the role assignment the attack created on the
vault scope, which `ScopeLocked` blocked during the window (F9).

### 8.7 Hard-delete the twin identity (delete + purge)
```bash
az ad app delete --id "$TWIN_APP_ID"                              # soft-delete
TWIN_APP_OBJ=$(az rest --method get \
  --url "https://graph.microsoft.com/v1.0/directory/deletedItems/microsoft.graph.application?\$filter=appId eq '$TWIN_APP_ID'" \
  --query "value[0].id" -o tsv)
az rest --method delete --url "https://graph.microsoft.com/v1.0/directory/deletedItems/$TWIN_APP_OBJ"
```
`az ad app delete` only soft-deletes: the app is restorable for **30 days with the same object id**,
which would reactivate every assignment above. The purge closes that dormant foothold.

### 8.8 Destroy local credentials and state copies
```bash
cd ~/projects/l8-twin
sha256sum state-*.json >> ~/projects/l8-evidence/post-teardown/SHA256SUMS   # hash before shred
shred -u twin.key twin.pem state-backup.json state-poisoned.json state-*.json
```
Keep (not shredded): `twin.crt` (public part only) and the SHA-256 manifest. The private key never
survives teardown (RoE §6).

### 8.9 Verify
```bash
EXPECTED_SUB="<SUB>" \
CI_OBJECT_ID="$(az ad sp list --filter "displayName eq 'app-lp-tc-ci'" --query "[].id" -o tsv)" \
  ./scripts/l8/verify-teardown.sh                      # require FAIL 0 (orphans, recycle bin, role, locks)
```
Type `<SUB>` yourself, with the value of `$SUB` noted at the start of the window: do not take it from `az account show` at this point, because the script checks the active subscription against it.
If FAIL ≠ 0 → `./scripts/l8/cleanup-teardown.sh` (dry-run first, then `APPLY=1`), then re-verify.
Only once FAIL 0: `echo "WINDOW END $(date -u +%FT%TZ)" >> ~/projects/l8-evidence/window.log`.

### 8.10 Close
```bash
cd ~/projects/l8-evidence
find . -type f ! -name 'SHA256SUMS*' -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS
```
Then move the RoE `Approved → Executed` (one PR), and record the verify run id in the report (§11).

## 9. Evidence index
| Phase | Evidence | File |
|-------|----------|------|
| Baseline | CI/twin roles, diagnostics, firewall | `~/projects/l8-evidence/before/*` |
| Equivalence | role diff | `~/projects/l8-twin/CI.json`, `TWIN.json` |
| S1 | ABAC denial + control + alerts | `~/projects/l8-evidence/s1/*` |
| S2 | PR plan, destroy success, denied replay | `~/projects/l8-evidence/s2/*` |
| S3 | identity-assign success (+ L2 secret) | `~/projects/l8-evidence/s3/*` |
| Teardown | NotFound checks | `~/projects/l8-evidence/after/*` |

## 10. Post-exercise
- [ ] Write the report (portfolio centerpiece).
- [ ] RoE lifecycle: `Approved` → `Executed` → `Closed` (new PR each).
- [ ] Redact IDs before the repo goes public (L10).
- [ ] **Backlog:**
  - Require **plan approval** (not just code approval) before apply — code review misses state-borne destruction (S2).
  - **Redesign `Dev Resource Manager`** (least privilege): remove delete on durable resources (vault, vnet, NSG, private endpoints, identity) and on IAM (`roleAssignments/*`); keep delete on ephemeral (web apps, plans, web tests). Remove `KeyVault/vaults/delete` entirely (defense in depth with the lock).
  - Enable Key Vault purge protection; split durable/ephemeral state.