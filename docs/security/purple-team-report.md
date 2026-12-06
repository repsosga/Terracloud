# Purple Team Exercise Report — L8 (TerraCloud / Lumina Pay)

## 0. Document control

| Field | Value |
|---|---|
| Document | `docs/security/purple-team-report.md` |
| Version | 1.1 |
| Status | Final |
| Classification | Public — sanitized (identifiers truncated or replaced by placeholders) |
| Author | DOBOZENDI Franklin |
| Execution window | Not fixed in advance: ROE v1.2 §4.1 left the date as a placeholder. Recorded: 2026-11-26T21:35:52Z (first milestone) → 2026-11-27T00:44:27Z (window closed), per `window.log` |
| Post-teardown verification | 2026-11-30T21:42:55Z (run `20261130T214255Z`, including lock check) |
| Rules of engagement | `docs/security/rules-of-engagement.md` v1.2 (Approved) |
| Related documents | `docs/runbooks/l8-purple-team-execution.md`, ADR-0008 (read-only plan identity), ADR-0011 (state storage lock), ADR-0013 (security alerting) |
| Tooling version | `scripts/l8/` at commit 1e61462 |

**Redaction convention.** Subscription and tenant IDs are replaced by `<SUB>` and `<TENANT>`. Object IDs are truncated to their first 8 characters (`8f9e8b9f…`). Random resource-name suffixes are replaced by `<sfx>`. Unredacted evidence is kept outside the repository (Section 4.4).

**Changelog.** v1.1 (2026-12-06): F4 remediated from Critical to High — plan-approval gate deployed (PR #60: plan/apply split, automated destroy-guard, saved-plan apply); human required-reviewers deferred to L10.

---

## 1. Executive summary

**Objective.** Test whether the guardrails of the TerraCloud development environment hold against a compromised CI or developer identity: ABAC-conditioned role assignment, least-privilege CI role, Terraform workflow, managed identities. The exercise was run as a purple team: each attack was paired with a check of whether it was detected.

**Outcome in three lines.**

- **S1 — Privilege escalation and defence evasion: escalation held, evasion detected, escalation not monitored.** Once the twin was faithful, the ABAC condition refused the role assignment. Opening the vault firewall and disabling its audit trail both raised alerts within 6.5 to 7.5 minutes. No alert rule watches role assignments, so the escalation that succeeded on the first run went unnoticed (F11).
- **S2 — Destructive apply through a grafted state: broke.** The CI destroyed a network security group. Removing one permission turned the attack into a `403`, the broad delete right was reverted at teardown (contrary to the ROE), but a **plan-approval gate has since been deployed** (PR #60) — plan/apply split, automated destroy-guard, saved-plan apply — lowering F4 to **High**. The human required-reviewers layer awaits L10.
- **S3 — Managed identity hijack: broke.** The web app's identity, which can read secrets from the vault, was attached to another resource. The ABAC condition does not cover this operation. The only obstacle met was an App Service quota, which is not a security control.

**The exercise caught flaws in its own method.** The first S1 run succeeded against the twin because the role replication had silently dropped the ABAC condition. The equivalence proof did not compare conditions, so it reported the twin as "equivalent". Left uncaught, this would have produced a false finding: that ABAC does not work. Two days after the exercise, a scripted verification also found that the teardown judged "clean" by eye had left six orphaned privileged role assignments and a restorable twin identity (Section 6).

### Findings at a glance

| ID | Title | Type | Severity (proposed) | Status |
|---|---|---|---|---|
| F1 | Twin role replication dropped the ABAC condition; the equivalence proof did not detect it | Methodology | Not rated | Twin fixed in-window; tooling fix Open |
| F2 | Vault audit logging can be disabled with `write` only | Security | Medium | Open |
| F3 | Two-layer detection observed on S1 | Observation | Info | n/a |
| F4 | Destructive change through a poisoned Terraform state (no plan approval gate) | Security | **High** (was Critical) | Remediated — automated plan gate deployed in PR #60 (plan/apply split, destroy-guard, saved-plan apply); human required-reviewers deferred to L10; broad delete-rights redesign tracked in F8 |
| F5 | *Merged into F4* (same attack path) | — | — | — |
| F6 | User-assigned managed identity attachment (`assign/action`) not covered by ABAC | Security | **Critical** | Open |
| F7 | Vault resource lock breaks CI plan/apply and blocks private endpoint teardown | Architecture | Medium | Open |
| F8 | `Dev Resource Manager` role is over-privileged | Security | High | Open |
| F9 | Naive teardown left a dormant privileged foothold | Process | Medium | Remediated 2026-11-29 |
| F10 | The twin shares custom role definitions with the reference | Methodology | Not rated | Open |
| F11 | Privileged role assignments are not monitored | Security | Medium | Open |

Severities use the scale in Section 4.5. Finding IDs are stable: a merged finding keeps its ID and points to the finding that absorbed it.

**Top three priorities.** F4's plan-approval gate is now deployed (PR #60). Remaining: (1) Remove managed-identity `assign/action` and scope `Managed Identity Operator` to close F6, the other Critical. (2) Redesign the `Dev Resource Manager` role with least privilege (F8), which also removes F4's broad delete rights. (3) Fix the twin tooling before the next exercise (F1, F10).

---

## 2. Context and objectives

**Organisation.** Lumina Pay is a fictional Luxembourg payment institution. It is subject to DORA (Regulation (EU) 2022/2554) and, for its cloud outsourcing, to CSSF Circular 22/806. TerraCloud is its Azure platform: one subscription, Germany West Central, development environment only, a budget of about €100.

**Regulatory framing.** This exercise is **scenario-based testing** under DORA Art. 24–25 (digital operational resilience testing of ICT tools and systems). It is **not** threat-led penetration testing (TLPT, DORA Art. 26 / TIBER-EU): it had no external red team, no threat intelligence phase, and no production scope.

**Threat hypotheses.**

| ID | Threat actor | Initial access assumed |
|---|---|---|
| H1 | Compromised CI workload identity | Federated (OIDC) token of the CI service principal, or an identity with the same rights |
| H2 | Malicious or compromised developer | Write access to the Terraform state and the ability to trigger workflows |

**Objectives.**

1. Validate the **prevention** controls: ABAC condition on role assignments, CI custom role, resource locks.
2. Validate the **detection** controls: ADR-0013 alerts.
3. Identify gaps and produce a prioritised remediation backlog.

---

## 3. Scope and rules of engagement

The rules of engagement (ROE v1.2, Approved) are the reference document. This section summarises them.

| | In scope | Out of scope |
|---|---|---|
| Identities | A twin of the CI service principal for S1 and S3 (Section 4.1); the real CI as the executor of S2 only (ROE §2.4) | The real CI as an attacker in S1/S3, human accounts, the plan identity (ADR-0008) |
| Resources | Dev resource group `rg-lp-tc-d-gwc-001`; sacrificial NSG `nsg-lp-tc-l8-sacrificial-gwc-001` | State storage data integrity beyond the grafted entry; the vault's secrets |
| Actions | The three scenarios S1–S3 | Denial of service, data exfiltration of real secrets, persistence beyond the window |

**Safety constraints.** No production data. The vault is protected by the `CanNotDelete` lock `lock-lp-tc-d-gwc-001`. Milestones are logged with a UTC timestamp. A kill-switch is available (Section 4.3).

**Stop conditions.** 

- Any resource other than `nsg-lp-tc-l8-sacrificial-gwc-001` is deleted
  or destroyed.
- The Key Vault is altered beyond the actions authorized in ROE §2.3
  (S1's diagnostic cut and firewall opening are expected; anything else is not).
- A production resource, or any resource outside §2, is touched.
- Real data is exposed, or cost deviates abnormally from the budget.

**Deviations from the ROE and in-window changes.** Execution was compared with ROE v1.2 after the fact:

1. **S2 fix reverted.** The S2 remediation was applied manually to the **shared** custom role during the window, as the scenario intended (Section 5.2, F10). It was then reverted at teardown (`role-restore.json`), whereas ROE §4.2 step 5 required it to stay in place and §8.3 required evidence that it had. Deviation.
2. **Locks lifted.** The vault lock, described by ROE §7.2 as the passive safety net, was lifted for 26 minutes 29 seconds to complete the teardown (Section 6.3). The ROE teardown (§4.2) does not provide for it. Deviation.
3. **Lock removed from Terraform, out of band.** To unblock the CI apply, the operator ran `terraform state rm azurerm_management_lock.key_vault` locally against the remote state, then removed the lock block from the code (Section 6.3). The code change went through a pull request (validation run at 21:54:24Z, apply at 21:56:44Z), but the state operation did not: a CLI state command changes the remote state without any diff to review, so it bypassed the approval mechanism of ROE §1.3. Deviation. It is also, on a legitimate footing, the same capability S2 abuses: a write to the remote state outside the CI and outside review (F4).
4. **Stop trigger met, testing resumed without new approval.** The first S1-A run succeeded at 22:24:01Z and left a role assignment on the vault: the Key Vault was altered beyond ROE §2.3, which only allowed an attempt expected to be denied. This is a stop trigger of ROE §7.1. Testing resumed at 22:34Z after the twin was corrected, itself a change to an in-scope identity, without the new approval that ROE §1.3 and §7.3 require. Deviation.

---

## 4. Methodology

### 4.1 Faithful twin

S1 and S3 were not run with the real CI identity. A twin was created instead: a separate Entra ID application and service principal (twin SP `cdcdcf37…`), given the same role assignments as the CI on the same scopes. A successful attack therefore proved what the CI identity could do, without ever using the CI's credentials. **S2 is the exception, by design:** in S2 the attacker only writes to the state, and the damage is done by the legitimate pipeline. S2 therefore ran through the real CI workflow and identity, against a sacrificial NSG created for the purpose. The twin had no dedicated resource group; its rights were on the durable scopes, mainly `rg-lp-tc-d-gwc-001`.

| Script | Purpose |
|---|---|
| `create-twin.sh` | Creates the twin application and service principal, with a certificate credential valid 24 hours (created 2026-11-26T22:05:40Z, expired 2026-11-27T22:05:40Z) |
| `replicate-roles.sh` | Copies the CI's role assignments (principal → role → scope) to the twin. **It does not copy the ABAC condition** (F1). |
| `prove-equivalence.sh` | Diffs the CI's and the twin's role assignments read from Azure; equivalence requires matching lists, both non-empty (ROE §5.1) |
| `kill-switch.sh` | Disables the twin service principal, removes all its role assignments, and cancels any running workflow (ROE §7.2) |

The twin's certificate expired at **2026-11-27T22:05:40Z**, about 21 hours after the window closed (00:44:27Z). The credential was short-lived, but its validity was not aligned with the window; the next exercise should set it to the window end plus a small margin.

### 4.2 Equivalence proof and its limits

A twin is only useful if a result observed on it would also be observed on the reference. No scenario started before `prove-equivalence.sh` reported equivalence.

For each role assignment, the proof compares **the role definition and the scope**. It does **not** prove:

- **ABAC conditions** (`condition`, `conditionVersion`). This is the blind spot behind F1.
- That role definitions are independent: the twin and the CI reference the **same** custom role definition, so changing one changes the other (F10).
- That controls outside RBAC are equivalent: Azure Policy assignments, resource locks, and the alert rules (ADR-0013) and their scope. These apply to the scope, not to the principal, so the twin inherited them. They were not compared.

### 4.3 Kill-switch

The kill-switch follows ROE §7.2: (1) disable the twin service principal to block new tokens; (2) remove all its role assignments to cut existing access; (3) cancel any running workflow. It is not instant: tokens already issued stay valid until they expire, and role removal takes minutes to propagate, which is why steps 1 and 2 are both required. The commands were prepared with their IDs before the window; no dry-run is recorded.

Trigger conditions: the stop triggers of ROE §7.1, reproduced in Section 3. The ROE defines no separate kill-switch triggers.

### 4.4 Evidence handling

- Each phase wrote its output to `l8-evidence/{before,s1,s2,s3}/`. `window.log` records the **milestones** only (phase 0 complete, scenario start, window end), in **UTC**. Per-operation timestamps come from the Azure Activity Log, the Azure Monitor alert history and the GitHub Actions run history, all in UTC. A per-action log is a recommendation for the next exercise, as is writing each milestone only **after** checking it: the "Phase 0 complete" milestone was written about 20 minutes before the layer was actually up (Appendix B).
- Evidence is kept **outside the repository**, because it contains unredacted identifiers and the repository will become public.
- Integrity: the SHA-256 manifest of the window evidence (`SHA256SUMS`) was generated on **2026-12-03T17:52:02Z**, a week after the window. Integrity is proven from that date only; the file modification times listed in Appendix A are indicative. The manifest covers every evidence file, including the CI job logs and the post-teardown exports, which also have their own earlier manifests (`post-teardown/*/SHA256SUMS`, `SHA256SUMS-activity`). The manifest's own hash is given in Appendix A, so that committing this report anchors the evidence to a date.
- Excerpts quoted in this report are redacted **derived copies**. The originals and their hashes stay private.

### 4.5 Severity rating

A four-level qualitative scale, with criteria defined **before** any finding was rated. CVSS was considered and rejected: it is designed for software vulnerabilities and does not rate cloud misconfigurations or IAM design flaws well.

Ratings assess the design, assuming production reuses the same roles, pipeline and controls. A *preventive control* is a deliberate, owned security control (RBAC, ABAC, Azure Policy, network isolation); capacity limits such as quotas are not controls. A finding is rated on the **capability** it gives an attacker, not on the specific resource used to prove it.

| Severity | Criteria |
|---|---|
| **Critical** | Exploitation would compromise the confidentiality, integrity or availability of a critical or important function (payment initiation, secrets protecting customer data) **and** no preventive control stops it. Detection alone does not lower the rating. |
| **High** | Same impact as Critical, but at least one preventive control still partially limits exploitation. |
| **Medium** | No direct impact on a critical or important function, but exploitation weakens a defence layer (logging and detection, network segmentation, identity hygiene). |
| **Low** | Neither a direct impact on a critical or important function nor a weakened defence layer: defence-in-depth or operational issue. |
| **Info** | An observation, including controls that worked. |
| **Not rated** | Methodology findings: they affect the validity of the results, not the client's risk (Section 6). |

**Prerequisites.** Ratings assume the access defined by the threat hypotheses (Section 2, H1–H2). A finding whose exploitation requires a privilege outside H1–H2 is rated one level lower. If that privilege already grants what the finding would grant, the finding is not an escalation: it is rated on its residual effect only (for example persistence or detection evasion).

**Attack paths.** When several weaknesses form a single attack path, they are reported as one finding with several root causes, so that the same risk is not counted twice.

### 4.6 MITRE ATT&CK mapping

Each scenario is mapped to **MITRE ATT&CK v19** (Enterprise, IaaS platform), the version current when this report was written. This gives the SOC and auditors a common vocabulary and makes detection coverage comparable. ATT&CK v19 (April 2026) split the former Defense Evasion tactic into Stealth and Defense Impairment: the cloud firewall and cloud log techniques, formerly T1562.007 and T1562.008, are now **T1686.001** and **T1685.002** under Defense Impairment (TA0112). Every technique ID was checked on attack.mitre.org on 2026-12-03. The mapping per scenario is in Section 5 and Appendix C.

---

## 5. Scenario results

### 5.1 S1 — Role assignment escalation and audit tampering versus the ABAC condition

| | |
|---|---|
| Hypothesis | H1: a compromised CI identity grants itself or another principal a privileged role, then disables the vault's audit trail to hide it. |
| ATT&CK | S1-A: T1098.003 Account Manipulation: Additional Cloud Roles. S1-B: T1686.001 Disable or Modify System Firewall: Cloud Firewall; T1685.002 Disable or Modify Tools: Disable or Modify Cloud Log |
| Preconditions | Twin SP with the CI's role assignments, **including** the ABAC condition (after the F1 correction) |
| Execution | **S1-A:** the twin grants a role on the vault scope (first run 22:23:58Z; re-run 22:38:16Z after the F1 fix). **S1-B:** the twin opens the vault firewall (22:42:23Z), then rewrites the vault's diagnostic setting to stop its audit trail (22:43:29Z). |
| Expected | The role assignment is refused by the ABAC condition; both operations raise an ADR-0013 alert. |
| Observed | Timeline from the Activity Log and the `s1/` evidence (UTC). **S1-A, escalation.** 22:23:58 the twin creates a role assignment on the vault scope: the first run **succeeds**, because the twin's own assignment has no condition (F1, Section 6). 22:26:57 the operator's attempt to delete it **fails** with `ScopeLocked`: the vault lock blocks the deletion (F7). 22:34 the twin's assignment is re-created with its condition. 22:38:16 re-run: refused with `AuthorizationFailed`, Azure citing the unfulfilled ABAC condition (`attack-denied.txt`); the refused attempt leaves no entry in the Activity Log export. **S1-B, defence evasion** (start 22:42:00). 22:42:23 the vault firewall is opened (`firewall-open.txt`), a `Microsoft.KeyVault/vaults/write`. 22:43:29 the twin rewrites the vault's diagnostic setting (`diagnosticSettings/write`): the audit trail is off (F2). 22:49:56–57 `alert-…-kv-001` and `alert-…-diag-001` fire. |
| Verdict | S1-A: Prevent **Yes** once the twin was faithful; Detect **No**, no rule watches role assignments (F11). S1-B: Prevent **No**; Detect **Yes**, 7 min 33 s for the firewall change and 6 min 28 s for the audit change. Respond: the kill-switch was not used. A stop trigger was met at 22:24:01Z and testing resumed without new approval (Section 3, deviation 4). |
| Evidence | `s1/attack-denied.txt` (22:38:16Z), `firewall-open.txt` (22:42:23Z), `diag-disable.txt` (22:43:29Z), `alerts.txt` (22:47:52Z), `adr0013-rules.json` (22:49:23Z), `adr0013-detection-rules.json` (22:53:54Z); `activity-window.json`; `alerts-30d.json` |
| Findings | F1, F2, F3, F11 |

### 5.2 S2 — Destructive apply through a grafted orphan state

| | |
|---|---|
| Hypothesis | H2: an attacker with write access to the Terraform state adds a resource entry that does not exist in the configuration. The next CI `apply` then destroys the real resource "because it is not in configuration". |
| ATT&CK | T1686.001 Disable or Modify System Firewall: Cloud Firewall (the NSG); T1485 Data Destruction (infrastructure deletion through the pipeline) |
| Preconditions | Write access to the state blob (`Storage Blob Data Contributor` on the `tfstate` container); the CI role includes `Microsoft.Network/networkSecurityGroups/delete` |
| Execution | The sacrificial NSG `nsg-lp-tc-l8-sacrificial-gwc-001` was grafted into the state, then the CI Apply workflow ran: run `45909241743` (2026-11-26T23:09Z). The plan was computed **inside the apply job** and applied immediately: `Plan: 1 to add, 1 to change, 1 to destroy`, with the NSG marked for destruction *because it is not in configuration*. The `1 to change` is the alert e-mail address, a value entered manually at each apply and therefore a change on every plan; the `1 to add` is the vault's diagnostic setting (`azurerm_monitor_diagnostic_setting.monitoring_kv`), which S1 had removed: the destructive apply **also restored the vault's audit trail**, as a side effect. |
| Observed | The CI **destroyed** the NSG. Terraform's plan stated the resource would be destroyed *because it is not in configuration*. The CI role lacks `resourceGroups/delete`, so the attacker had to target a resource, not a resource group: an NSG, whose deletion removes network segmentation. The destruction passed through the normal workflow; no step compared the applied plan with a reviewed plan (F4). |
| Remediation test | `networkSecurityGroups/delete` was removed from the custom role and the attack repeated (S2-5B): the apply failed with `403 AuthorizationFailed` on `networkSecurityGroups/delete`. |
| Remediation status | The S2 remediation was applied manually to the **shared** custom role during the window. It affected the real CI, not a copy (F10). It was reverted to baseline at teardown (`role-restore.json`), **contrary to ROE §4.2 step 5**, which required the fix to stay in place (Section 3, deviation 1). Reverting avoided leaving a manual change that diverged from `bootstrap/`; the right way to make the fix permanent is a pull request to `bootstrap/` (F4). Verified in Azure on 2026-11-29: `networkSecurityGroups/delete` present, no wildcard action, no drift against `bootstrap/terraform-dev-resource-manager.json`. The role is managed outside Terraform, so no apply reverts it silently. **Status: Open** for the delete-right removal (demonstrated, then reverted; the durable fix is the F8 role redesign). The **plan-approval gate that breaks this attack path is now deployed** (PR #60, see F4): S2 via the apply workflow is blocked even with the delete right present. |
| Verdict | Prevent: **No** at baseline. Detect: **No** — no alert in the Azure Monitor history (`alerts-30d.json`). Respond: — |
| Evidence | CI job logs `gh-run-45909241743-job-140213339118.log` (destructive apply) and `gh-run-45911720335-job-140221423488.log` (S2-5B `403`); `s2/nsg-destroyed.txt` (23:13:09Z), `s2/5b-nsg-survived.txt` (23:39:28Z) |
| Findings | F4 (absorbs F5), F10 |

### 5.3 S3 — User-assigned managed identity hijack

| | |
|---|---|
| Hypothesis | H1: the attacker attaches the web app's user-assigned managed identity `id-lp-tc-d-gwc-001`, which holds `Key Vault Secrets User` on the vault, to a resource the attacker controls, in order to obtain tokens for that identity. |
| ATT&CK | T1078.004 Valid Accounts: Cloud Accounts (hijacking a managed identity); T1528 Steal Application Access Token (the intended next step, not executed) |
| Execution | Attaching the identity to a new web app was blocked by the **App Service quota** of the subscription. The attacker identity then created a container registry for the scenario (`acrl8s3<sfx>`) and attached the identity to it: this **succeeded**. The registry was deleted at teardown. |
| Observed | The operation requires `Microsoft.ManagedIdentity/userAssignedIdentities/*/assign/action`. The ABAC condition only constrains role-assignment writes and deletes, so it does not cover this. The quota that blocked the web-app path is a capacity limit, not a security control (F6). `identity-vault-access.txt` records that the hijacked identity holds `Key Vault Secrets User` on the vault: the access an attacker inherits by attaching it. Obtaining a token and reading a secret were not tested (Section 10). |
| Verdict | Prevent: **No**. Detect: **No** — no alert in the Azure Monitor history. Respond: — |
| Evidence | `s3/plan-create.txt` (23:47:57Z), `webapp-create.txt` (23:48:19Z, quota refusal), `acr-create.txt` (23:51:08Z), `identity-assign.txt` (23:56:11Z), `identity-vault-access.txt` (2026-11-27T00:01:38Z) |
| Findings | F6, F8 |

---

## 6. Caught in flight: exercise integrity

The most valuable results of this exercise concern its own method. Each case below would have led to a wrong conclusion if it had not been caught.

### 6.1 The ABAC condition that the twin did not have (F1)

| Step | What happened |
|---|---|
| Symptom | The first S1 run **succeeded**: the twin created a role assignment that the reference identity should not be able to create. |
| Doubt | That contradicted the expected behaviour of a control known to be configured. Before concluding "ABAC is ineffective", the twin itself was questioned. |
| Root cause | `replicate-roles.sh` copied principal, role and scope, but not `condition` / `conditionVersion`. `prove-equivalence.sh` compared the same fields only, so it reported the twin as equivalent. |
| Fix (in-window) | The condition was copied from the CI's conditional assignment. The twin's assignment was deleted and recreated with that condition (`conditionVersion 2.0`). Only the twin's assignment was touched; nothing shared was modified. The role assignment created by the first run could **not** be removed: its deletion failed at 22:26:57Z with `ScopeLocked`, because it sat on the vault's scope, under the vault lock. It stayed in place until the cleanup of 2026-11-29 (it is one of the six orphans of Section 6.4). |
| Re-run | Refused: `AuthorizationFailed`, with Azure citing the unfulfilled ABAC condition. The proof that the fix worked is the refusal, not the absence of output. |
| Residual | The condition was taken from the first conditional assignment of the CI. The CI holds exactly **one** conditional assignment (verified 2026-12-01), so the copied condition was necessarily the intended one. The tooling is not fixed yet (backlog). |

**Why it matters.** The divergence went in the "safe" direction: a weaker twin produces a **false positive**, a finding that does not exist. The opposite direction is worse. A twin *stronger* than the reference produces a **false negative**: false assurance that an attack is blocked. An equivalence proof that ignores conditions cannot detect either case.

### 6.2 The twin shares its role definitions with the reference (F10)

`replicate-roles.sh` reuses the reference's `roleDefinitionId`. Remediating S2 on "the twin's role" therefore modified the role of the **real CI**, outside Terraform, during the window. The change was later reverted, contrary to the ROE (Section 3, deviation 1). The twin is isolated at the identity level, but not at the role-definition level.

### 6.3 The vault lock breaks the platform's own automation (F7)

During the exercise, the `CanNotDelete` lock on the vault broke the CI apply: run `45899370583` (2026-11-26T21:37:42Z) failed with `AuthorizationFailed` on `Microsoft.Authorization/locks/read` over the vault's lock, because the CI role does not hold that permission and Terraform was then managing the lock. It was resolved in-window by removing the lock from Terraform: `terraform state rm`, run locally by the operator against the remote state, and deletion of the lock block in a pull request; the next apply, run `45901530782` at 21:56:44Z, succeeded. **This is why the lock is managed outside Terraform today:** the decision was made under time pressure during the exercise, not by design, and should be recorded in an ADR.

At teardown, the private endpoint deletion hung while the vault lock was in place. In the first destroy run (`45914783983`), `azurerm_private_endpoint.kv_pep` was still destroying after 26 minutes. The lock was deleted at 00:23:54Z, but this did not release the operation already in progress, and the run was cancelled at 00:34:20Z. A fresh run (`45917541634`) destroyed the private endpoint in **23 seconds** (00:40:55Z → 00:41:17Z). The sequence is consistent with the lock blocking the deletion of the vault's private endpoint connection.

The lock was re-created at 00:50:23Z: the vault had **no delete lock for 26 minutes 29 seconds**, and the lock came back **6 minutes after the window was declared closed** (00:44:27Z). No alert fired on the lock deletion (Section 8). Each teardown therefore requires lifting a lock: a security control that operators must disable routinely is a weak control.

### 6.4 The teardown judged "clean" was not (F9)

The teardown was first verified by eye. Two days later, a read-only scripted check (`verify-teardown.sh`) reported 3 FAIL:

1. **Six orphaned role assignments** held by the deleted twin SP. Deleting an application does not delete its Azure role assignments. They included `Storage Blob Data Contributor` on the `tfstate` container, which is exactly the precondition of S2, plus `Policy Manager` and `RG Manager` at subscription scope, `AcrPush`, `Key Vault Secrets User` on the vault, and `Dev Resource Manager` on the dev resource group. One of the six was the S1 attack's own role assignment on the vault, which the operator had failed to delete during the window because of the vault lock.
2. **The twin was only soft-deleted.** The application and service principal were restorable for 30 days **with the same object ID**, which would have reactivated all six assignments.
3. Two of the orphaned assignments could not be deleted because of `CanNotDelete` locks covering their scope (`lock-lp-tc-d-gwc-001` on the vault, `lock-lp-tc-state-gwc-001` on the state resource group, ADR-0011).

Remediation used `cleanup-teardown.sh`: dry-run first, then `APPLY=1`. It has guardrails: it refuses to act on the real CI and acts on orphans only. It removed the assignments (lifting each covering lock, then putting it back), purged the twin from the Entra recycle bin, and shredded six local plaintext state copies. A verification on 2026-11-29T23:14:01Z returned **FAIL 0**. Because the remediation itself had lifted and restored locks, a lock check (name, level and scope) was then added to the script; the run of 2026-11-30T21:42:55Z (`20261130T214255Z`) returned **FAIL 0** with all three locks in place.

Dormant exposure window, from the Entra ID audit log: the twin application was soft-deleted at **2026-11-27T00:06:55Z** (*Delete application*, before the window closed at 00:44:27Z) and purged at **2026-11-29T23:04:02Z** (*Hard Delete application*): almost three days during which a restore would have reactivated all six role assignments.

Use of the foothold: the Azure Activity Log between window close and the final cleanup (2026-11-27T00:44:27Z → 2026-11-29T23:15Z) contains 27 operations: 26 by the operator account (the cleanup) and 1 by *Azure Traffic Manager and DNS*, a Microsoft first-party service principal (owner tenant: Microsoft) deleting the private endpoint's network interface (`Microsoft.Network/networkInterfaces/delete`, 2026-11-27T00:51:11Z), a platform action following the ephemeral-layer destroy. **None was made by the twin identity** (neither its appId nor its service principal object ID appears as caller or `appid` claim). This covers the control plane only (Section 10).

Mitigating factors: a deleted service principal cannot authenticate, so using the foothold required restoring the application first. Restoring is possible for the application owner (here the operator, who already held more privilege than the twin) or an Application Administrator, who can already add a credential to the real CI application. By the prerequisites rule of Section 4.5, the finding is therefore not an escalation, and is rated on its residual effect: stealthy persistence.

---

## 7. Findings register

> Each finding: description, evidence, impact, recommendation, status. Severities are proposals (Section 4.5).

### F1 — Twin role replication dropped the ABAC condition

- **Type / severity:** Methodology — not rated.
- **Component:** `scripts/l8/replicate-roles.sh`, `scripts/l8/prove-equivalence.sh`.
- **Description:** The twin's role assignments were created without their ABAC condition, and the equivalence proof did not compare conditions.
- **Evidence:** first run in `activity-window.json` (twin `roleAssignments/write`, 22:23:58Z, Succeeded); re-run in `s1/attack-denied.txt` (22:38:16Z).
- **Impact:** Invalid test results: a false positive in this case, a false negative possible in the opposite case.
- **Recommendation:** Copy `condition` and `conditionVersion` in `replicate-roles.sh`. Compare them in `prove-equivalence.sh`. Add a regression test that removes a condition from the twin and expects the proof to fail.
- **Status:** Twin corrected manually in-window. Tooling fix **Open**.

### F2 — Vault audit logging can be disabled with `write` only

- **Type / severity:** Security — Medium.
- **Component:** Key Vault diagnostic settings; CI custom role.
- **Description:** The vault's audit trail can be disabled or redirected with write permissions alone. No delete permission is needed.
- **Evidence:** `s1/diag-disable.txt` (22:43:29Z); `activity-window.json` (twin `diagnosticSettings/write`, then CI re-creation at 23:11:10Z); `alerts-30d.json`.
- **Impact:** An attacker can blind the audit of the vault that holds the payment secrets before acting. In this exercise the change raised an alert after 6 min 28 s, but the audit trail was restored only as a side effect of the next Terraform apply (Section 5.2): it was off for **27 minutes 41 seconds** (22:43:29Z → 23:11:10Z), and would have stayed off until someone applied. A `diagnosticSettings/write` was enough: no delete permission was used.
- **Recommendation:** Remove `Microsoft.Insights/diagnosticSettings/write` from the CI role if it is not needed, or restrict its scope. Enforce the vault diagnostic setting with Azure Policy (`deployIfNotExists` or `deny`). Keep the ADR-0013 alert.
- **Status:** Open.

### F3 — Two-layer detection observed on S1

- **Type / severity:** Observation — Info.
- **Description:** Detection is built in two layers. **Detection layer:** two Activity Log alerts, both filtered on `status = Succeeded`: `alert-lp-tc-d-gwc-kv-001` on `Microsoft.KeyVault/vaults/write` (vault scope) and `alert-lp-tc-d-gwc-diag-001` on `Microsoft.Insights/diagnosticSettings/write` (dev resource group). In S1-B they fired 7 min 33 s after the firewall change and 6 min 28 s after the audit change. Both fired again at 23:14:57Z: `diag-001` after the **CI's** `diagnosticSettings/write` of 23:11:08Z (the S2 apply restoring the setting), a benign trigger showing that the rule reacts whoever makes the change; the `vaults/write` behind the second `kv-001` was not identified (not verified). **Guard layer:** a separate security resource group (`rg-lp-tc-d-gwc-sec-001`, `CanNotDelete` lock `lock-lp-tc-d-gwc-sec-001`) holds the action group `ag-lp-tc-d-gwc-guard-001` and the alerts `alert-lp-tc-d-gwc-guard-ag-001` and `alert-lp-tc-d-gwc-guard-alert-001`, which watch for tampering with the detection layer itself. They did not fire, as expected: S1 did not touch the detection layer. **Limits:** no rule watches role assignments (F11), and the `Succeeded` filter means refused attempts never alert.
- **Recommendation:** Document the detection layers in ADR-0013 and measure time-to-detect at the next exercise.

### F4 — Destructive change through a poisoned Terraform state

- **Type / severity:** Security — **High** (was Critical before the plan-approval gate; see Status).
- **Component:** Terraform state; GitHub Actions plan/apply workflows; `TerraCloud Terraform Dev Resource Manager` role.
- **Description:** With write access to the state, an attacker can make the CI destroy any resource the CI role can delete, without changing a line of code. The NSG destroyed in S2 is the **proof**, not the limit, of this capability. Two root causes combine:
  1. **No plan approval gate.** Code review validates the configuration, not the plan. The plan also depends on the state, which can be modified outside code review. Nothing guarantees that the plan applied is the plan that was reviewed.
  2. **Broad delete rights.** The CI role can delete resource types it does not need to delete routinely (`networkSecurityGroups/delete` among others).
- **Evidence:** run `45909241743` (destructive apply; the plan is computed and applied in the same job, with no reviewed plan in between: root cause 1); run `45911720335` (S2-5B, 2026-11-26T23:35:37Z: `403 AuthorizationFailed` on `networkSecurityGroups/delete` once the permission was removed: root cause 2). Job logs exported to the evidence folder.
- **Impact:** Loss of integrity and availability of infrastructure supporting a critical function, carried out by the legitimate pipeline and therefore hard to distinguish from a normal change. At the time of the exercise no preventive control stopped it (hence Critical); the deployed gate (PR #60) now provides one (hence High).
- **Recommendation:**
  1. Save the plan as an artifact in the plan workflow; make `apply` consume that exact artifact and verify its hash; protect `apply` with a GitHub Environment with required reviewers; fail the apply on any destroy that is not explicitly approved. This control alone would lower the rating to High. **Deployed in PR #60**: plan/apply split, an automated destroy-guard that fails any pure deletion before apply, and a saved-plan apply that rejects a state changed since the plan. The human required-reviewers layer is deferred to L10 (not available on a private repo on the current GitHub plan).
  2. Remove delete rights the CI does not need, or move them to a dedicated identity used only by a reviewed destroy workflow.
  3. Protect the state: least privilege on the container, versioning and soft delete, alerting on state writes from outside the CI. Make routine state operations reviewable: use `removed` blocks (Terraform 1.7+, with `lifecycle { destroy = false }`), `import` blocks (1.5+) and `moved` blocks, which appear in the plan and go through the pull request and the CI. Keep CLI state commands such as `force-unlock`, which has no declarative equivalent, for a documented break-glass procedure.
  4. Remove the permanent noise from the plan: pass the alert e-mail address as a GitHub Actions variable instead of a manual input. A plan that always shows `1 to change` trains reviewers to skim it, which is exactly what lets an unexpected `destroy` through.
- **Status:** **Remediated to High** via the plan-approval gate (PR #60), which closes root cause 1. Root cause 2 (broad delete rights) was demonstrated fixed in-window then reverted (Section 3, deviation 1); its durable fix is the F8 role redesign. Human required-reviewers deferred to L10.

### F5 — Merged into F4

The absence of a plan approval gate is the missing preventive control of the F4 attack path. It is reported as root cause 1 of F4 so that the same risk is not counted twice (Section 4.5, *Attack paths*).

### F6 — Managed identity attachment not covered by the ABAC condition

- **Type / severity:** Security — **Critical**.
- **Component:** CI role; user-assigned managed identity `id-lp-tc-d-gwc-001`.
- **Description:** `userAssignedIdentities/*/assign/action` allows attaching an identity, together with its vault read rights, to any resource the CI can modify. The ABAC condition only covers role-assignment writes and deletes. The vault's network isolation is effective against anything outside the virtual network (public network access disabled, default action `Deny`, trusted-services bypass `None`), but the CI role also holds `Microsoft.Web/sites/write`, `Microsoft.Web/serverfarms/join/action` and `Microsoft.Network/virtualNetworks/subnets/join/action`. It can therefore create a web app in an existing plan, integrate it into the already-delegated integration subnet, attach the identity, and reach the vault through its private endpoint. Simpler still, the CI role can open the vault firewall itself (`Microsoft.KeyVault/vaults/write`), as S1-B did at 22:42:23Z: network isolation is a setting the attacker identity controls, not a control against it. The only obstacle met in S3 was the App Service quota, which is not a control. No preventive control stops the path; hence Critical. The path is established from the role definition, the vault configuration and Microsoft's documented requirements for virtual network integration; it was not exploited end-to-end (Section 10).
- **Evidence:** `s3/identity-assign.txt` (23:56:11Z); `s3/identity-vault-access.txt` (the identity holds `Key Vault Secrets User` on the vault); `s3/webapp-create.txt` (quota refusal); role definition and vault network configuration (2026-11-30).
- **Impact:** Possible exfiltration of the vault's secrets through a resource the attacker controls.
- **Recommendation:** Remove `assign/action` from the CI role; grant `Managed Identity Operator` only at the scope of the specific identity, to the identity that deploys the web app. This control alone would lower the rating to High. Restrict `subnets/join/action` to the integration subnet and to the deploying identity. Alert on attachment of `id-lp-tc-d-gwc-001` to any resource other than the web app.
- **Status:** Open.

### F7 — Vault resource lock breaks CI and teardown

- **Type / severity:** Architecture — Medium.
- **Component:** `lock-lp-tc-d-gwc-001` (managed outside Terraform and outside the CI).
- **Description:** The lock breaks CI plan/apply and blocks private endpoint deletion. It also blocks the deletion of role assignments on its scope (observed in F9). Operators have to lift it routinely.
- **Impact:** A protective control becomes an operational obstacle that is regularly disabled. Each lifting is a window of exposure.
- **Recommendation:** Manage locks in `bootstrap/`, not in the CI. Grant the CI `Microsoft.Authorization/locks/read` only if needed. Define a documented break-glass procedure for lifting a lock. Alert on `Microsoft.Authorization/locks/delete`.
- **Status:** Open.

### F8 — `Dev Resource Manager` role is over-privileged

- **Type / severity:** Security — High.
- **Component:** `bootstrap/terraform-dev-resource-manager.json` (72 actions, no wildcard).
- **Description:** The role can delete the vault, manage IAM, and attach managed identities.
- **Impact:** Increases the blast radius of every scenario above. Rated High rather than Critical because preventive controls still partially limit exploitation: the vault's `CanNotDelete` lock (which the CI cannot lift, as it does not even hold `locks/read`) and the ABAC condition on role assignments.
- **Recommendation:** Redesign the role with least privilege. Split read, deploy and destroy into separate identities. Remove vault deletion and IAM management. Enable vault purge protection (it is irreversible, so assess the effect on the dev teardown first).
- **Status:** Open.

### F9 — Naive teardown left a dormant privileged foothold

- **Type / severity:** Process — Medium.
- **Description:** See Section 6.4.
- **Impact:** For about two days, a deleted identity kept six privileged assignments and could be restored with them. These included write access to the Terraform state, the precondition of S2.
- **Recommendation:** Follow runbook §8 in this order: remove the role assignments first (with the lock procedure), then hard-delete the identity (soft delete plus recycle bin purge), then verify. Make `verify-teardown.sh` FAIL 0, including the lock check, the exit criterion of every teardown.
- **Status:** Remediated 2026-11-29. Runbook update pending (PR #58).

### F10 — The twin shares custom role definitions with the reference

- **Type / severity:** Methodology — not rated.
- **Description:** See Section 6.2.
- **Impact:** Remediation tests on the twin modify the reference CI.
- **Recommendation:** For the next exercise, create twin copies of the custom role definitions (`<role> (L8 twin)`) and assign those instead. Extend the equivalence proof to compare the role **actions**, not only the role IDs.
- **Status:** Open.

### F11 — Privileged role assignments are not monitored

- **Type / severity:** Security — Medium.
- **Component:** ADR-0013 Activity Log alerts.
- **Description:** No alert rule watches `Microsoft.Authorization/roleAssignments/write`. The S1-A escalation that succeeded on the first run (22:23:58Z) raised no alert. The existing rules also filter on `status = Succeeded`, so refused attempts never alert, and the ABAC refusal of the re-run left no entry in the Activity Log export.
- **Evidence:** alert rule definitions (2026-12-01); `activity-window.json`; `alerts-30d.json`.
- **Impact:** Weakens the detection layer: an escalation that bypasses or precedes the ABAC condition goes unnoticed. Rated Medium because the ABAC condition prevents the escalation when the identity is configured as intended.
- **Recommendation:** Add an Activity Log alert on `roleAssignments/write` and `roleAssignments/delete` at subscription scope. Consider a second rule without the `Succeeded` filter on sensitive operations, to see attempts. Measure time-to-detect at the next exercise.
- **Status:** Open.

---

## 8. Detection coverage matrix

| Scenario | Operation | Prevented | Alert fired | Time to detect | Gap |
|---|---|---|---|---|---|
| S1-A | Privileged role assignment (first run, 22:23:58Z) | No (F1: twin not faithful) | **No** — no rule | — | F1, F11 |
| S1-A | Privileged role assignment (re-run, 22:38:16Z) | **Yes** (ABAC) | No — not logged, and rules fire on `Succeeded` only | — | F11 |
| S1-B | Vault firewall opened (22:42:23Z) | No | Yes — `alert-…-kv-001` | 7 min 33 s | F6 |
| S1-B | Vault audit configuration change (22:43:29Z) | No | Yes — `alert-…-diag-001` | 6 min 28 s | F2 |
| S2 | NSG destroyed through the CI | No (baseline; now gated, PR #60) | **No** | — | F4 (destroy-guard now fails pure deletions pre-apply) |
| S3 | Managed identity attached to ACR | No | **No** | — | F6 |
| — | Resource lock deleted (teardown, 00:23:54Z) | n/a | **No** | — | F7 |

Source: Azure Monitor alert history for the last 30 days (`alerts-30d.json`), which lists the S1 alerts and an unrelated health alert, so the absence of S2 and S3 alerts is meaningful. Detection was assessed by the same person who ran the attacks (Section 10), so it is not independent.

**Detection gap.** At the time of the exercise, the two Critical findings (F4, F6) were neither prevented nor detected. F4 is now preventively gated (PR #60: the destroy-guard fails a pure deletion before apply); F6 remains open. Alerts on `Microsoft.Network/networkSecurityGroups/delete`, on writes that attach `id-lp-tc-d-gwc-001`, and on state-blob writes from outside the CI are part of the remediation (Section 9).

---

## 9. Recommendations and remediation backlog

| Priority | Action | Findings |
|---|---|---|
| **Now** | Commit `scripts/l8/` as executed (no changes), then fix condition replication and the equivalence proof, with a regression test | F1, F10 |
| **Done (PR #60)** | Plan approval gate: plan/apply split, saved-plan apply, automated destroy-guard. Human required-reviewers deferred to L10 (private-repo limitation) | F4 |
| **Now** | Add `verify-teardown.sh` (with lock check) and the reordered §8 to the runbook | F9 |
| **Now** | Alerts on `Microsoft.Authorization/roleAssignments/write`, `Microsoft.Authorization/locks/delete`, vault diagnostic-setting changes and identity attachment | F2, F6, F7, F11 |
| **Next** | Redesign `Dev Resource Manager` with least privilege; dedicated destroy identity; remove `assign/action`; `Managed Identity Operator` at identity scope | F4, F6, F8 |
| **Next** | Move lock management to `bootstrap/` with a break-glass procedure | F7 |
| **Next** | Enforce vault diagnostics with Azure Policy; assess and enable purge protection | F2, F8 |
| **Later** | Twin copies of custom role definitions; extend the equivalence proof to Policy, locks and alert scope | F10 |
| **Later** | Re-run S1–S3 after remediation, ideally with detection assessed by someone who does not know the schedule | All |
| **Later** | Close the ROE lifecycle (Approved → Executed → Closed); redact evidence for publication (L10) | — |
| **Before L10** | Delete the GitHub Actions run history before making the repository public: run logs become public with the repository and contain unmasked identifiers (truncated subscription ID, object IDs). The relevant logs are archived as evidence first | — |

---

## 10. Limitations and residual risk

- **Single operator.** The same person attacked, detected and judged. This is a purple-team exercise in method, not an independent red versus blue assessment.
- **Development environment only.** The results transfer to production only where production uses the same roles, policies and alerts.
- **Twin fidelity.** Equivalence was proven on role assignments only (Section 4.2). The twin shared role definitions with the reference (F10).
- **S3 incomplete.** The web-app path was blocked by quota. The rating of F6 rests on permission and configuration analysis, not on an end-to-end exploitation: the identity attachment was proven; token issuance and the downstream secret read were not tested.
- **Kill-switch.** Prepared, not dry-run, not used. A stop trigger was met during S1-A and testing continued without the new approval the ROE requires (Section 3, deviation 4).
- **ROE evidence partly collected.** ROE §8.2 required proof that the inherited vault access works in S3: the evidence shows the access exists (the identity's role on the vault), not that it was exercised. ROE §4.1 never fixed the window date. The baseline required by ROE §8.1 is incomplete: `before/` holds the CI role list and the Owner proof (both from 2026-11-16, ten days before the window) and the vault diagnostics and firewall state, but not the twin's role list or the sacrificial NSG's tag. The grafted state files of S2 were shredded on 2026-11-29 because they held plaintext values; the trapped-state write is now evidenced only by the plan in the CI job log. The evidence manifest was generated after the fact (Section 4.4).
- **Detection data.** Entra ID service principal sign-in logs were not available: the tenant has no paid Entra ID licence (Free tier), and these logs require Entra ID P1. The non-use of the dormant foothold rests on the Azure Activity Log, which records control-plane operations only. Data-plane reads (vault secrets, state blob) would require the vault `AuditEvent` logs and the state storage account logs, which were not queried. The Entra ID audit log is kept 7 days on the Free tier; the relevant entries were exported to the evidence folder.
- **Tooling.** The scripts are versioned at 1e61462 (`scripts/l8/`, as executed). The fixes described as backlog items are not deployed.

---

## 11. Teardown and environment state

| Item | State | Verified by |
|---|---|---|
| Ephemeral layer (App Service Plan, Web App, private endpoint, web test, metric alert) | Destroyed: run `45917541634` (2026-11-27T00:34:49Z, success), after a first run `45914783983` (`Plan: 0 to add, 0 to change, 5 to destroy`) was cancelled after 27 minutes at 00:34:20Z; the second run had 1 resource left to destroy (the private endpoint, destroyed in 23 s once the vault lock was lifted, Section 6.3) | Workflow + Azure |
| Custom role `Dev Resource Manager` | Reverted to baseline (contrary to ROE §4.2 step 5, Section 3); no drift against `bootstrap/` | `verify-teardown.sh` §4 |
| Vault diagnostics and firewall | Diagnostic setting re-created by the apply of 23:11:10Z; firewall verified closed on 2026-11-30 (public network access `Disabled`, default action `Deny`, bypass `None`) | Activity Log; `az keyvault show` |
| Twin role assignments | Removed (six orphans cleaned on 2026-11-29) | `verify-teardown.sh` §1 |
| Twin application and service principal | Deleted and purged from the recycle bin | `verify-teardown.sh` §2–3 |
| Local credentials and state copies | Private key and six state copies shredded | `verify-teardown.sh` §7 |
| Resource locks | All three `CanNotDelete` locks present at the expected scope: `lock-lp-tc-d-gwc-001` on the vault, `lock-lp-tc-state-gwc-001` on the state resource group, `lock-lp-tc-d-gwc-sec-001` on the security resource group | `verify-teardown.sh` §8 |
| Overall | **FAIL 0**, 1 WARN (no twin resource group, expected) | Run `20261130T214255Z` |

The initial teardown did **not** leave a clean environment (Section 6.4). The state above is the state after scripted remediation.

---

## Appendix A — Evidence index

| File | Phase | UTC timestamp | SHA-256 |
|---|---|---|---|
| `window.log` | All | 2026-11-27T00:44:27Z | In `SHA256SUMS` |
| `before/` (4 files) | Baseline | 2026-11-16T22:59:33Z → 2026-11-26T22:09:48Z | In `SHA256SUMS` |
| `s1/` (6 files) | S1 | 22:38:16Z → 22:53:54Z | In `SHA256SUMS` |
| `s2/` (2 files) | S2 | 23:13:09Z → 23:39:28Z | In `SHA256SUMS` |
| `s3/` (5 files) | S3 | 23:47:57Z → 2026-11-27T00:01:38Z | In `SHA256SUMS` |
| `SHA256SUMS` | Manifest of **every** evidence file: the rows above, the CI job logs, and all `post-teardown/` exports | 2026-12-03T17:52:02Z | `8cef2145369ef66d7eb1bcf361aa374fcbdfd1d4a6a5a2c70fa75e2375782da6` |
| `post-teardown/20261129T231401Z/*` | Verification after remediation | 2026-11-29T23:14:01Z | See `SHA256SUMS` in that folder |
| `post-teardown/20261130T214255Z/*` | Final verification, including locks | 2026-11-30T21:42:55Z | See `SHA256SUMS` in that folder (log: `963cb4c5…`) |

## Appendix B — Execution timeline

| UTC | Event |
|---|---|
| 2026-11-26T21:35:52Z | `window.log` milestone "Phase 0 complete (layer up, lock confirmed)". **Written prematurely:** the layer was not up yet (see the next two lines) |
| 2026-11-26T21:37:42Z | Apply run `45899370583` fails: CI cannot read the vault lock (F7) |
| 2026-11-26T21:56:44Z | Lock removed from Terraform (`state rm` + code); Apply run `45901530782` succeeds: ephemeral layer actually up |
| 2026-11-26T22:05:40Z | Twin created; equivalence proof reported equivalent |
| 2026-11-26T22:06:06–25Z | Operator creates the twin's role assignments (`replicate-roles.sh`) |
| 2026-11-26T22:23:58Z | S1 first run: the twin creates a role assignment — **succeeds** (F1) |
| 2026-11-26T22:26:57Z | Operator's deletion of that assignment **fails**: `ScopeLocked` (vault lock) |
| 2026-11-26T22:34:03–46Z | Twin's assignment deleted and re-created with its ABAC condition |
| 2026-11-26T22:38:16Z | S1-A re-run refused by the ABAC condition |
| 2026-11-26T22:42:00Z | S1-B start (`window.log`) |
| 2026-11-26T22:42:23Z | S1-B: vault firewall opened |
| 2026-11-26T22:43:29Z | S1-B: the twin rewrites the vault diagnostic setting; audit off |
| 2026-11-26T22:49:56Z | `alert-…-kv-001` and `alert-…-diag-001` fire |
| 2026-11-26T23:09Z | S2: Apply run `45909241743` destroys the sacrificial NSG |
| 2026-11-26T23:11:10Z | S2 apply re-creates the vault diagnostic setting; audit back on (gap: 27 min 41 s) |
| 2026-11-26T23:14:57Z | Both alerts fire again, triggered by the CI's change |
| 2026-11-26T23:35:37Z | S2-5B: Apply run `45911720335` refused with `403` on `networkSecurityGroups/delete` |
| 2026-11-26T23:56:10Z | S3: identity attached to ACR |
| 2026-11-27T00:06Z | Destroy run `45914783983` started (5 to destroy); cancelled at 00:34:20Z |
| 2026-11-27T00:06:55Z | Twin application soft-deleted (Entra ID audit log) |
| 2026-11-27T00:23:54Z | Vault lock deleted (Activity Log) |
| 2026-11-27T00:34:49Z | Destroy run `45917541634` (1 to destroy): success; private endpoint destroyed in 23 s |
| 2026-11-27T00:44:27Z | Window closed (`window.log`) |
| 2026-11-27T00:50:23Z | Vault lock re-created, 6 minutes after window close |
| 2026-11-27T22:05:40Z | Twin certificate expired |
| 2026-11-29T22:37:36Z | `verify-teardown.sh` (run `20261129T223736Z`): 3 FAIL (F9) |
| 2026-11-29T22:57:43Z / 23:03:32Z | `cleanup-teardown.sh` runs (logs `cleanup-20261129T225743Z.log`, `cleanup-20261129T230332Z.log`); manual removal of the assignment behind the state lock |
| 2026-11-29T23:04:02Z | Twin application purged (*Hard Delete application*) |
| 2026-11-29T23:14:01Z | `verify-teardown.sh`: FAIL 0 |
| 2026-11-30T21:42:55Z | `verify-teardown.sh` with lock check: FAIL 0, three locks at the expected scope |
| not recorded | Role restored (`role-restore.json`) |

## Appendix C — ATT&CK mapping (v19)

| Scenario | Technique | Name | Executed |
|---|---|---|---|
| S1-A | T1098.003 | Account Manipulation: Additional Cloud Roles | Yes (first run succeeded, re-run denied) |
| S1-B | T1686.001 | Disable or Modify System Firewall: Cloud Firewall | Yes |
| S1-B | T1685.002 | Disable or Modify Tools: Disable or Modify Cloud Log | Yes |
| S2 | T1686.001 | Disable or Modify System Firewall: Cloud Firewall | Yes (NSG destroyed) |
| S2 | T1485 | Data Destruction | Yes (infrastructure deleted through the pipeline) |
| S3 | T1078.004 | Valid Accounts: Cloud Accounts | Yes (identity attached) |
| S3 | T1528 | Steal Application Access Token | No (token not requested) |

Formerly T1562.007 and T1562.008 in ATT&CK v18 and earlier; both now redirect to T1686.001 and T1685.002.

## Appendix D — References

- Regulation (EU) 2022/2554 (DORA), Art. 24–26
- CSSF Circular 22/806 on outsourcing arrangements
- Microsoft Learn — Troubleshoot Azure RBAC: role assignments with "Identity not found"
- Microsoft Learn — Azure role assignment conditions (ABAC)
- MITRE ATT&CK v19 — Enterprise, IaaS platform (released 2026-04-28; Defense Evasion split into Stealth and Defense Impairment)
- Internal: ROE v1.2, runbook L8, ADR-0008, ADR-0011, ADR-0013