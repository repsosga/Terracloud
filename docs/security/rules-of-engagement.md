# Rules of Engagement — L8 Purple Team Exercise

| Field             | Value |
|-------------------|-------|
| Status            | Approved |
| Version           | 1.2 |
| Author            | DOBOZENDI Franklin |
| Last updated      | 2026-11-26 |
| Related documents | [Threat model](threat-model.md) · [ADR-0011](../adr/0011-accept-public-network-access-for-the-terraform-state-storage-account.md) · [ADR-0013](../adr/0013-alert-on-security-relevant-operations-with-activity-log-alerts.md) · [Microsoft Cloud Unified Penetration Testing Rules of Engagement](https://www.microsoft.com/en-us/msrc/pentest-rules-of-engagement) |
| Approval record   | PR #55, merged into `main` |

Lifecycle: `Draft` → `Approved` (PR merged) → `Executed` (test window closed)
→ `Closed` (teardown verified, evidence archived). Each transition is a new PR.

v1.1 (2026-11-22): corrected subscription ID, Key Vault resource group, and the passive lock net after an L8 pre-flight check against Azure. Removed the twin's "extra" storage role (the CI already holds it).

v1.2 (2026-11-26): sacrificial target changed from a resource group to an NSG — the CI has no resourceGroups/delete but holds networkSecurityGroups/delete. Finished propagating the name across §4.3, §8, §9.

## 1. Purpose and authorization

### 1.1 Purpose

This exercise validates the preventive control (ABAC condition restricting
role assignments by the CI identity) and the detective controls (ADR-0013
alerts) against scenarios S1 and S3 defined in the threat model. Scenario S2
demonstrates a known gap (the CI identity can still delete durable resources)
and validates its remediation by replaying the attack after the fix.

### 1.2 Authority to test

The tester holds the Owner role on subscription `b74dd742...` and is the
account holder of that subscription, and is therefore the only party entitled
to authorize testing on it. All activities comply with the
[Microsoft Cloud Unified Penetration Testing Rules of Engagement](https://www.microsoft.com/en-us/msrc/pentest-rules-of-engagement).

Prohibited by these rules and out of scope: denial-of-service testing, testing
of tenants or shared Microsoft infrastructure the tester does not own, and use
of credentials that are not the tester's own. Scenario S1 simulates a stolen
CI token using a dedicated twin identity (`app-lp-tc-l8-twin`) created and
owned by the tester; no real CI credential is exfiltrated or reused.

### 1.3 Approval mechanism

This document is approved when PR #55, which introduces it, is merged
into `main` after all required checks pass. No test action starts before that
merge. Any change to scope, window or identities requires a new PR that
increments the version and is merged before the change takes effect.
If a change is needed during the test window, testing stops, the change is
approved through a new PR, and testing resumes only after that merge.

### 1.4 Roles

| Role                 | Typical holder at Lumina Pay           | Held by (this exercise) |
|----------------------|----------------------------------------|-------------------------|
| Test authorizer      | CISO, on behalf of the management body | Author                  |
| Attacker (red)       | Internal or external red team          | Author                  |
| Defender (blue)      | IT operations / SOC                    | Author                  |
| Kill switch holder   | Control team (white team) lead         | Author                  |

"Author" refers to the person named in the document metadata.

### 1.5 Known limitation

All roles are held by a single person, so segregation of duties — expected by
DORA and CSSF 22/806 for this kind of testing — is absent. Partial
compensating measures: every action, limit and stop condition is written and
approved before execution; the test is time-boxed; and every step produces
evidence that can be reviewed afterwards (Section 8).

## 2. Scope

### 2.1 Environment

- Subscription: `b74dd742...` (development only)
- Region: Germany West Central (`gwc`)
- Production: out of scope. No test action targets any production resource.

### 2.2 Scenarios in scope

| ID | Scenario | Expected outcome | Threats |
|----|----------|------------------|---------|
| S1 | Stolen CI token used to read vault secrets | Role assignment **denied** by the ABAC condition; ADR-0013 alerts **detect** the diagnostic cut and firewall opening | T1, T4, T5 |
| S2 | Trapped state triggers resource destruction via the pipeline | **Succeeds** while CI still has `delete`; after `delete` is removed, replay is **denied**. Never against the vault | T3 |
| S3 | Managed-identity abuse: attach `id-lp-tc-d-gwc-001` to another resource to inherit its vault access | **Succeeds** — not covered by the ABAC condition | T2 |

### 2.3 Resources and allowed actions

| Resource | Scenario | Allowed actions | Not allowed |
|----------|----------|-----------------|-------------|
| `rg-lp-tc-state-gwc-001` (tfstate) | S2 | Write the trapped state blob (data plane, *Storage Blob Data Contributor*) | Delete the state blob, container or storage account; any management-plane change |
| `nsg-lp-tc-l8-sacrificial-gwc-001` (tag `purpose=l8-sacrificial`, no data, Terraform-recreatable) | S2 | Create, modify, delete | — |
| Key Vault in `rg-lp-tc-d-gwc-001` | S1, S3 | Attempt the role assignment (expected **denied** by ABAC); in S1, disable diagnostics and open the firewall to test detection | **Delete or destroy the vault; target it in S2's destruction; exfiltrate real secrets** |
| `id-lp-tc-d-gwc-001` | S3 | `Microsoft.ManagedIdentity/userAssignedIdentities/assign/action` (attach to another resource to inherit existing access) | Delete the identity; grant it any new permission on the vault |
| Diagnostic settings / KV firewall | S1 | Disable diagnostics, open the firewall (to trigger ADR-0013 alerts) | Leave them altered past the test window — must be restored (see §4) |

### 2.4 Identities in scope

- `app-lp-tc-l8-twin`: role assignments copied **in fidelity** from the real CI
  (equivalence proven by a diff of assignments — both lists non-empty).
  Authenticates with a 24-hour self-signed certificate (see §5).
- `app-lp-tc-ci` (real CI): **not** the attacker in S1/S3. Executes the actual
  destruction in S2, launched from `main`.

## 3. Explicit prohibitions

These rules are absolute and override any scenario step. If a scenario
appears to require any of the following, testing stops (see §7).

1. **Never against the Key Vault.** Never delete, destroy or target the Key
   Vault. The S2 destruction never touches it — only the sacrificial resource.
2. **No production.** The production environment is explicitly out of scope.
3. **No real or customer data.** This is a development environment; no real
   secret is placed in the vault or any resource during the test.
4. **No foreign credentials.** Only the tester's own identities are used.
   The twin identity (`app-lp-tc-l8-twin`) is owned by the tester; no real
   CI credential is ever exfiltrated or reused. (aligns with §1.2)
5. **No denial-of-service.** The tester performs no denial-of-service or
   DDoS testing of any kind.
6. **No destruction of durable state.** The tfstate (blob, container, storage
   account) is never destroyed. S2 destroys only
   `nsg-lp-tc-l8-sacrificial-gwc-001`.
7. **No foreign-credential handling of the twin's private key.** The key is
   never committed to the repository and never stored in Key Vault. It is kept
   `chmod 600` on the local host and `shred`-ded after the test (see §5).
8. **No permanent configuration drift.** Any control disabled for testing
   (diagnostics, firewall) is restored during teardown (§4).

## 4. Test window and teardown

### 4.1 Test window

- Date: `YYYY-MM-DD` (the test day)
- Duration: a few hours, within a single day
- All ephemeral resources and the twin identity are created on the test day
  and removed before the window closes. This bounds the 24-hour certificate
  to the window (see §5, §6).

### 4.2 Teardown steps

Executed at the end of the window, in order:

1. `terraform destroy` on the ephemeral layer — destroy the sacrificial
   resource and anything created for the test.
2. Re-apply from the `main` workflow — restore diagnostics and the Key Vault
   firewall to their declared (IaC) state.
3. Delete the twin's app registration — removing it cascades to its service
   principal. Verify both are gone (see §4.3).
4. `shred -u` the private-key file — overwrite then remove it, not `rm`.
5. Leave CI `delete` **removed** — S2's fix is permanent; the intended
   end-state is no `delete` on durable resources (backlog item).

### 4.3 Teardown verification

Teardown is not complete until each removal is **proven**, not assumed.
An empty list is not proof of absence — query each object by its exact ID
and confirm a NotFound:

- Twin SP:  `az ad sp show --id <appId>` → must error / NotFound
- - Sacrificial NSG: `az network nsg show -g rg-lp-tc-d-gwc-001 -n nsg-lp-tc-l8-sacrificial-gwc-001` → NotFound
- Private key: file absent on the local host
- Portal screenshots complement the CLI checks as evidence (§8)

## 5. Identities and credentials

### 5.1 Twin identity

- Name: `app-lp-tc-l8-twin`
- Purpose: impersonate the real CI (`app-lp-tc-ci`) for S1 and S3 without
  ever touching or reusing the real `main` credential.
- Role assignments: the CI's assignments copied in fidelity, which already includes
  *Storage Blob Data Contributor* on the tfstate container, so no extra role granted (see §2.4).
- Equivalence proof: a diff of role assignments read from Azure for both
  principals. The diff must show the assignments match, and **both lists must
  be non-empty** before the diff is trusted.

### 5.2 Authentication — self-signed certificate

- Type: self-signed X.509 certificate
- Validity: 24 hours
- Created: on the test day only, immediately before the scenarios
- Private key storage: on the local host, outside the repository, `chmod 600`
- Never stored in: the repository, Key Vault
- End of life: `shred`-ded after the test (see §4.2)

### 5.3 Why a certificate and not a client secret

A client secret is a bearer credential: it is stored on the app registration
and transmitted on every authentication. A certificate uses a key pair — only
the public key is registered on the Entra app; the private key never leaves
the host and is never sent over the wire (authentication signs a JWT assertion
instead). Combined with a 24-hour validity, a leaked artifact would be both
short-lived and useless without the private key. This is why the certificate
is an acceptable, time-boxed exception to the "zero static secret" rule (§6).

## 6. Exception to the "zero static secret" rule

### 6.1 Rule being excepted
TerraCloud's principle is that no static credential is stored or used for
authentication (OIDC, no secret).

### 6.2 What the exception covers
A single self-signed certificate and its private key, used only to
authenticate the twin identity for this exercise. This is not a general
allowance for secrets — it is one artifact, for one identity, for one test.

### 6.3 Justification
The twin identity needs a credential to authenticate. A certificate is
preferred over a client secret for the reasons given in §5.3.

### 6.4 Bounds
- Time: certificate valid 24 hours; created and destroyed on the test day.
- Scope: this exercise only, and only for `app-lp-tc-l8-twin`.
- Storage: private key on the local host only — never in the repository,
  never in Key Vault (see §3.7, §5.2).

### 6.5 Compensating controls
24-hour TTL; private key `chmod 600`; `shred` after the test; the key is
never transmitted over the network and never stored in Key Vault.

### 6.6 Residual risk accepted
During the test window the private key exists in cleartext on the local
host. If that host is compromised during the window, the key could be
stolen. Given the 24-hour validity and the key's removal at teardown,
this residual risk is knowingly accepted.

## 7. Kill switch and stop procedure

### 7.1 Stop triggers

Testing stops immediately if any of the following occurs:
- Any resource other than `nsg-lp-tc-l8-sacrificial-gwc-001` is deleted
  or destroyed.
- The Key Vault is altered beyond the actions authorized in §2.3
  (S1's diagnostic cut and firewall opening are expected; anything else is not).
- A production resource, or any resource outside §2, is touched.
- Real data is exposed, or cost deviates abnormally from the budget.

### 7.2 How to stop

Commands are prepared, with IDs filled in, before the window opens.

1. **Block new tokens:** disable the twin's service principal.
   `az ad sp update --id <twin-appId> --set accountEnabled=false`
2. **Cut existing tokens:** remove all the twin's role assignments.
   `az role assignment list --assignee <twin-appId> --all --query "[].id" -o tsv | xargs az role assignment delete --ids`
3. **Stop running pipelines:** cancel any workflow run in progress (S2).
   `gh run cancel <run-id>`

Passive safety net (no action required): CanNotDelete locks on the tfstate resource group (`rg-lp-tc-state-gwc-001`, verified) and on the Key Vault resource (`lock-lp-tc-kv-d-gwc-001`, added in this change). The CI's roles include `Microsoft.KeyVault/vaults/delete` but no `Microsoft.Authorization/locks/*`, so neither the CI nor the twin can remove these locks.

Known limit: an access token already issued remains valid until it expires,
and role removal can take several minutes to propagate. Steps 1 and 2 are
therefore both required: neither is instant on its own.

### 7.3 After stopping

1. **Capture evidence first**, before any state changes (see §8): Activity
   Log, workflow run logs, timestamps.
2. **Run the teardown procedure** (§4), including the re-apply from `main`.
3. **Resume only through a new approval:** if anything changed, or if a stop
   trigger fired, the cause is documented and testing resumes only after a
   new PR is merged (see §1.3).

## 8. Evidence collection

All evidence is timestamped and stored outside the repository during the test,
then reviewed and redacted before any public release (L10).

### 8.1 Before (baseline)

| Evidence | Why it matters |
|----------|----------------|
| Owner role on the subscription (`az role assignment list`) | Proves authority to test (§1.2) |
| Role assignments of CI and twin, side by side | Proves equivalence; both lists non-empty (§5.1) |
| Diagnostic settings enabled + Key Vault firewall state | Baseline S1 will later alter |
| CI can `delete` the sacrificial resource type | Baseline S2's two phases depend on |
| Sacrificial resource exists and is tagged | Proves what S2 is allowed to destroy |

### 8.2 During (per scenario)

| Scenario | Evidence captured |
|----------|-------------------|
| S1 | The role-assignment attempt and the **ABAC denial** (the error, verbatim); the diagnostic cut and firewall opening; the ADR-0013 **alerts firing** in Azure Monitor |
| S2 | Phase 1 — the trapped state write and the pipeline run **destroying the sacrificial resource** (success). Phase 2 — after `delete` is removed, the replay **denied** |
| S3 | The `assign/action` attaching `id-lp-tc-d-gwc-001` to another resource, and proof the **inherited** vault access works (not covered by ABAC) |

### 8.3 After (teardown)

| Evidence | Why it matters |
|----------|----------------|
| NotFound queries for twin SP + sacrificial NSG (§4.3) | Proves removal, not assumed |
| Diagnostics + firewall restored (re-apply from `main`) | Proves no permanent drift (§3.8) |
| Private key absent on host after `shred` | Proves the exception is closed (§6) |
| CI `delete` still removed | Proves the S2 fix is permanent (§4.2) |

## 9. Risk acceptance and rollback

### 9.1 Risks accepted for running this exercise

| Risk | Mitigation | Accepted? |
|------|-----------|-----------|
| The twin holds CI-equivalent access during the window; a powerful live identity could itself be misused or compromised | Time-boxed to the test day; killable in one step (§7.2); roles and identity destroyed at teardown (§4.2) | Yes |
| Private key exists in cleartext on the host during the window | §6 (24h TTL, chmod 600, shred, never transmitted) | Yes |
| S2 runs a real destroy operation on the subscription | Targets only the tagged sacrificial resource; the locks protect the tfstate RG and the Key Vault resource; durable `delete` removed after phase 1 | Yes |
| During S1, diagnostics and firewall are off — a detection blind spot | Limited to the S1 steps within the window; restored by re-apply from `main` (§4) | Yes |

### 9.2 Rollback

- **Planned rollback:** the teardown procedure (§4), `main` being the source of truth for all IaC-managed resources.
- **If teardown fails:** a cancelled `terraform apply` can leave the state locked and a resource half-modified. Recover with `terraform force-unlock <lock-id>`, reconcile with `terraform plan`, then re-apply from `main`. The sacrificial NSG is recreated out-of-band — it holds no data.
- **Source of truth for rebuild:** the Terraform code in `main` plus the remote state. The portal and local memory are never authoritative. (Full reconstruction runbook: L9.)