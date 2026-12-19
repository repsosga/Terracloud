# Purple Team Exercise Report — L8 (TerraCloud / Lumina Pay)

## 0. Document control

| Field | Value |
|---|---|
| Document | `docs/security/purple-team-report.md` |
| Version | 1.5 |
| Status | Final |
| Classification | Public — sanitized (identifiers truncated or replaced by placeholders) |
| Author | DOBOZENDI Franklin |
| Execution window | Not fixed in advance: ROE v1.2 §4.1 left the date as a placeholder. Recorded: 2026-11-26T21:35:52Z (first milestone) → 2026-11-27T00:44:27Z (window closed), per `window.log` |
| Post-teardown verification | 2026-11-30T21:42:55Z (run `20261130T214255Z`, including lock check) |
| Remediation verification | 2026-12-08: retests T1 (`Audit`) and T2–T4 (`Deny`) of the F6 remediation, outside the exercise window (Section 12). 2026-12-10: retest T5, after `Policy Manager` moved to a dedicated governance identity (Section 12.5); security alerts deployed and detection test T6 passed (Section 12.6). 2026-12-14: S1-B replayed end to end with the real CI identity, milestone M4 (Section 12.7) |
| Rules of engagement | `docs/security/rules-of-engagement.md` v1.2 (Approved) |
| Related documents | `docs/runbooks/l8-purple-team-execution.md`, ADR-0004 (naming conventions), ADR-0005 (web app user-assigned identity), ADR-0008 (read-only plan identity), ADR-0011 (state storage lock), ADR-0013 (security alerting), `docs/backlog.md` (remediation backlog) |
| Tooling version | `scripts/l8/` at commit 1e61462 (default vault lock name updated in PR `chore/f6-t1-followup`); `scripts/f6/` (remediation, migration and retest tooling) and `.github/workflows/f6-t5-retest.yml`; `scripts/security-alerts.sh` and `scripts/t6-detection-test.sh` (alert apply and detection test T6); `scripts/m4/` and `.github/workflows/m4-s1b-replay.yml` (S1-B replay), as merged with v1.5 of this report |

**Redaction convention.** Subscription and tenant IDs are replaced by `<SUB>` and `<TENANT>`. Object IDs are truncated to their first 8 characters (`8f9e8b9f…`). Random resource-name suffixes are replaced by `<sfx>`. Unredacted evidence is kept outside the repository (Section 4.4).

**Changelog.** v1.5 (2026-12-14): scenario S1-B replayed end to end by the real infrastructure CI identity, with zero exposure; both ADR-0013 alerts fired, after 6 min 09 s and 5 min 49 s, and the vault was identical before and after (Section 12.7, roadmap milestone M4). Deviation from the roadmap recorded: Activity Log alerts replace KQL detection rules. v1.4 (2026-12-10): ten security alert rules deployed in `bootstrap/` and applied by an administrator (role assignments, lock deletion, policy changes and denials, events on the web app identity); detection test T6 passed 10/10 with a measured time to detect of 2 min 40 s to 8 min 53 s (Section 12.6). **F11 remediated**; the lock-deletion alert of F7 and recommendation 5 of F6 done; the previous copy of the governance state deleted (F6 recommendation 7). v1.3 (2026-12-10): `Policy Manager` moved from the CI identity to a dedicated governance identity, with its own GitHub environment and its own state container; retest T5 passed with the real CI identity (Section 12.5). **F6 lowered from Critical to High** (Section 7, F6). Accepted residual risks formalised (Section 9.1). v1.2 (2026-12-09): F6 remediation deployed and retested (Section 12): `assign/action` removed from the CI role, `Managed Identity Operator` scoped to the identity, Azure Policy `Deny` on attaching the identity to any other web app; tests T1–T4 passed. **F6 stays Critical**: the CI identity also administers Azure Policy, so it can switch the new control off (Section 7, F6). F7 partially remediated: the teardown no longer needs to lift the vault lock. A post-exercise incident (the vault left without its delete lock for about 23 h 38 min) and the deviations of the remediation phase are documented (Section 12.4). v1.1 (2026-12-06): F4 remediated from Critical to High — plan-approval gate deployed (PR #60: plan/apply split, automated destroy-guard, saved-plan apply); human required-reviewers deferred to L10. *Update 2026-12-19: the repository is public. The `Plan reviewer` environment now requires a reviewer: the single maintainer, with self-review allowed. The approval is a deliberate, recorded pause, not a four-eyes control ([history scan report, §6](history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19)).*

---

## 1. Executive summary

**Objective.** Test whether the guardrails of the TerraCloud development environment hold against a compromised CI or developer identity: ABAC-conditioned role assignment, least-privilege CI role, Terraform workflow, managed identities. The exercise was run as a purple team: each attack was paired with a check of whether it was detected.

**Outcome in three lines.**

- **S1 — Privilege escalation and defence evasion: escalation held, evasion detected, escalation not monitored.** Once the twin was faithful, the ABAC condition refused the role assignment. Opening the vault firewall and disabling its audit trail both raised alerts within 6.5 to 7.5 minutes. No alert rule watches role assignments, so the escalation that succeeded on the first run went unnoticed (F11). S1-B was replayed end to end on 2026-12-14 with the real CI identity: both alerts fired in about 6 minutes (Section 12.7); role assignments are now alerted on too (Section 12.6).
- **S2 — Destructive apply through a grafted state: broke.** The CI destroyed a network security group. Removing one permission turned the attack into a `403`, the broad delete right was reverted at teardown (contrary to the ROE), but a **plan-approval gate has since been deployed** (PR #60) — plan/apply split, automated destroy-guard, saved-plan apply — lowering F4 to **High**. The human required-reviewers layer awaits L10.
- **S3 — Managed identity hijack: broke.** The web app's identity, which can read secrets from the vault, was attached to another resource. The ABAC condition does not cover this operation. The only obstacle met was an App Service quota, which is not a security control. **A two-layer remediation has since been deployed and retested** (Section 12): the identity can only be attached through `Managed Identity Operator` at its own scope, and an Azure Policy `Deny` refuses its attachment to any web app other than the sanctioned one. v1.2 kept F6 Critical because the CI identity also held `Policy Manager` and could switch that policy off. **That role has since moved to a dedicated governance identity**, and retest T5 confirmed with the real CI identity that it can no longer modify the policy: F6 is now **High** (Section 12.5).

**The exercise caught flaws in its own method.** The first S1 run succeeded against the twin because the role replication had silently dropped the ABAC condition. The equivalence proof did not compare conditions, so it reported the twin as "equivalent". Left uncaught, this would have produced a false finding: that ABAC does not work. Two days after the exercise, a scripted verification also found that the teardown judged "clean" by eye had left six orphaned privileged role assignments and a restorable twin identity (Section 6). The remediation phase caught two more cases of the same kind: an Azure Policy reported as deployed had never been created, and a resource lock believed restored had not been (Section 12.3). The governance change of v1.3 caught one more: a temporary access that could not be revoked as planned, because a resource lock also protects the role assignments below it (Section 12.5).

### Findings at a glance

| ID | Title | Type | Severity (proposed) | Status |
|---|---|---|---|---|
| F1 | Twin role replication dropped the ABAC condition; the equivalence proof did not detect it | Methodology | Not rated | Twin fixed in-window; tooling fix Open |
| F2 | Vault audit logging can be disabled with `write` only | Security | Medium | Open |
| F3 | Two-layer detection observed on S1 | Observation | Info | n/a |
| F4 | Destructive change through a poisoned Terraform state (no plan approval gate) | Security | **High** (was Critical) | Remediated — automated plan gate deployed in PR #60 (plan/apply split, destroy-guard, saved-plan apply); human required-reviewers deferred to L10; broad delete-rights redesign tracked in F8 |
| F5 | *Merged into F4* (same attack path) | — | — | — |
| F6 | User-assigned managed identity attachment (`assign/action`) not covered by ABAC | Security | **High** (was Critical until v1.2) | Remediated to High — `Managed Identity Operator` at identity scope, Azure Policy `Deny`, and the policy administered by a dedicated governance identity; retests T1–T5 passed (Section 12); residual paths open (Section 7) |
| F7 | Vault resource lock breaks CI plan/apply and blocks private endpoint teardown | Architecture | Medium | Partially remediated — private endpoint removed from the teardown, so the lock no longer has to be lifted; lock-deletion alert deployed and tested (Section 12.6); lock management in `bootstrap/` and break-glass procedure Open |
| F8 | `Dev Resource Manager` role is over-privileged | Security | High | Open |
| F9 | Naive teardown left a dormant privileged foothold | Process | Medium | Remediated 2026-11-29 |
| F10 | The twin shares custom role definitions with the reference | Methodology | Not rated | Open |
| F11 | Privileged role assignments are not monitored | Security | Medium | Remediated — alerts on role assignment creation and deletion at subscription scope, tested by T6 (Section 12.6); refused attempts stay invisible (Section 10) |

*Update 2026-12-19: the repository is public. The `Plan reviewer` environment now requires a reviewer: the single maintainer, with self-review allowed. The approval is a deliberate, recorded pause, not a four-eyes control ([history scan report, §6](history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19)).*

Severities use the scale in Section 4.5. Finding IDs are stable: a merged finding keeps its ID and points to the finding that absorbed it.

**Top three priorities.** F4's plan-approval gate is deployed (PR #60), and F6 is remediated to High (Section 12.5): no finding is Critical any more. The missing alerts are deployed and tested (Section 12.6). Remaining: (1) Redesign the `Dev Resource Manager` role with least privilege (F8), which also removes F4's broad delete rights. (2) Protect `main` and the GitHub environments with required reviewers once the repository is public (L10): until then, a contributor with write access can change what the pipelines apply, a residual shared by F4 and F6 (Section 9.1). (3) Observe the identity rule on an actual attachment, and write one runbook entry per alert (ADR-0013 follow-ups). The twin tooling (F1, F10) must still be fixed before the next exercise. *Update 2026-12-19: the repository is public. `main` is protected by the `Protect Main` ruleset (pull request required with 0 approvals, no force-push, no deletion, no required status check). `Plan reviewer` requires a reviewer, the single maintainer, with self-review allowed: a recorded pause, not a four-eyes control. `governance` only allows deployments from `main` and has no required reviewer ([history scan report, §6](history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19)).*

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

The deviations of the remediation phase (2026-12-07 → 2026-12-10), which took place outside the exercise window, are listed separately in Sections 12.4 and 12.5.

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
- The remediation retests (Section 12) follow the same rules, with three improvements. Each run writes to its own folder, which is sealed with a SHA-256 manifest **at the end of the run**, not a week later, and then made read-only. The T2–T4 retest script refuses to write into a folder that is already sealed. Checks expected to find nothing are saved as JSON, so that an empty result reads `[]` rather than an empty file, which could also mean a failed command. The T1 folder was re-sealed once, after a delayed re-check of the Activity Log was added to it (Section 12.2). The folders are excluded from the repository (`.gitignore`); their manifests are anchored in Appendix A. The folders of the governance change and of retest T5 (Section 12.5) follow the same rules.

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
| Remediation status | Deployed and retested on 2026-12-08 (Section 12). The container-registry path used here is now closed by RBAC: the CI role no longer holds any container-registry write right. The web-app path is denied by Azure Policy. Since 2026-12-10 that policy is administered by a dedicated governance identity that the CI cannot use, and retest T5 confirmed that the CI can no longer modify it: F6 is now High (Section 7, F6; Section 12.5). |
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
  1. Save the plan as an artifact in the plan workflow; make `apply` consume that exact artifact and verify its hash; protect `apply` with a GitHub Environment with required reviewers; fail the apply on any destroy that is not explicitly approved. This control alone would lower the rating to High. **Deployed in PR #60**: plan/apply split, an automated destroy-guard that fails any pure deletion before apply, and a saved-plan apply that rejects a state changed since the plan. The human required-reviewers layer is deferred to L10 (not available on a private repo on the current GitHub plan). *Update 2026-12-19: the repository is public. The `Plan reviewer` environment now requires a reviewer: the single maintainer, with self-review allowed. The approval is a deliberate, recorded pause, not a four-eyes control ([history scan report, §6](history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19)).*
  2. Remove delete rights the CI does not need, or move them to a dedicated identity used only by a reviewed destroy workflow.
  3. Protect the state: least privilege on the container, versioning and soft delete, alerting on state writes from outside the CI. Make routine state operations reviewable: use `removed` blocks (Terraform 1.7+, with `lifecycle { destroy = false }`), `import` blocks (1.5+) and `moved` blocks, which appear in the plan and go through the pull request and the CI. Keep CLI state commands such as `force-unlock`, which has no declarative equivalent, for a documented break-glass procedure.
  4. Remove the permanent noise from the plan: pass the alert e-mail address as a GitHub Actions variable instead of a manual input. A plan that always shows `1 to change` trains reviewers to skim it, which is exactly what lets an unexpected `destroy` through.
- **Status:** **Remediated to High** via the plan-approval gate (PR #60), which closes root cause 1. Root cause 2 (broad delete rights) was demonstrated fixed in-window then reverted (Section 3, deviation 1); its durable fix is the F8 role redesign. Human required-reviewers deferred to L10. *Update 2026-12-19: the repository is public. The `Plan reviewer` environment now requires a reviewer: the single maintainer, with self-review allowed. The approval is a deliberate, recorded pause, not a four-eyes control ([history scan report, §6](history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19)).*

### F5 — Merged into F4

The absence of a plan approval gate is the missing preventive control of the F4 attack path. It is reported as root cause 1 of F4 so that the same risk is not counted twice (Section 4.5, *Attack paths*).

### F6 — Managed identity attachment not covered by the ABAC condition

- **Type / severity:** Security — **High** (Critical until v1.2; see *Why the rating is now High*).
- **Component:** CI role; user-assigned managed identity `id-lp-tc-d-gwc-001`.
- **Description:** `userAssignedIdentities/*/assign/action` allows attaching an identity, together with its vault read rights, to any resource the CI can modify. The ABAC condition only covers role-assignment writes and deletes. The vault's network isolation is effective against anything outside the virtual network (public network access disabled, default action `Deny`, trusted-services bypass `None`), but the CI role also holds `Microsoft.Web/sites/write`, `Microsoft.Web/serverfarms/join/action` and `Microsoft.Network/virtualNetworks/subnets/join/action`. It can therefore create a web app in an existing plan, integrate it into the already-delegated integration subnet, attach the identity, and reach the vault through its private endpoint. Simpler still, the CI role can open the vault firewall itself (`Microsoft.KeyVault/vaults/write`), as S1-B did at 22:42:23Z: network isolation is a setting the attacker identity controls, not a control against it. The only obstacle met in S3 was the App Service quota, which is not a control. At the time of the exercise, no preventive control stopped the path; hence Critical. The path is established from the role definition, the vault configuration and Microsoft's documented requirements for virtual network integration; it was not exploited end-to-end (Section 10).
- **Evidence:** `s3/identity-assign.txt` (23:56:11Z); `s3/identity-vault-access.txt` (the identity holds `Key Vault Secrets User` on the vault); `s3/webapp-create.txt` (quota refusal); role definition and vault network configuration (2026-11-30).
- **Impact:** Possible exfiltration of the vault's secrets through a resource the attacker controls.
- **Remediation deployed (2026-12-06 → 2026-12-08).** Two layers, each answering one question:
  - *RBAC: who can attach the identity.* `Microsoft.ManagedIdentity/userAssignedIdentities/*/assign/action`, the write and delete rights on identities and the write and delete rights on container registries were removed from `Dev Resource Manager` (pushed to Azure on 2026-12-07, Section 12.4, R1). `Managed Identity Operator` is granted to the CI service principal (`8f9e8b9f…`) at the scope of `id-lp-tc-d-gwc-001` only. The assignment is managed in `bootstrap/`, applied by an administrator on 2026-12-07T23:28Z: by design, the CI must not grant itself roles. The CI keeps the right to attach this identity, because it deploys the web app that uses it.
  - *Azure Policy: where it can be attached.* `deny-webapp-mi-attach`, assigned to the dev resource group, denies any `Microsoft.Web/sites` request whose `identity.userAssignedIdentities` contains `id-lp-tc-d-gwc-001`, unless the web app is the sanctioned one (`webapp-lp-tc-d-gwc-001<sfx>`). The definition defaults to `Audit`; the assignment is in `Deny`, confirmed at the start of the T2–T4 run (2026-12-08T23:36Z).
  - Pull requests: #62 (initial policy, role and `Managed Identity Operator` code), `feat/f6-mi-attach-hardening` (`bootstrap/` made a Terraform root), `fix/f6-policy-identity-field` (policy fix), `feat/f6-policy-deny`.
  - The policy was **not active** from the merge of PR #62 (2026-12-06T22:56:53Z) until 2026-12-08T19:37:56Z: Azure had rejected its definition (Section 12.3).
- **Remediation deployed (2026-12-09 → 2026-12-10): separation of duties.** The CI identity no longer administers the policy that constrains it.
  - *Governance identity.* A dedicated application, `app-lp-tc-ci-governance` (`333d7cd0…`), with no secret and no certificate, holds `TerraCloud Terraform Policy Manager` at subscription scope, `Reader` on the dev resource group, and `Storage Blob Data Contributor` on a dedicated state container. Its only federated credential accepts the OIDC subject `environment:governance` of this repository, with immutable owner and repository IDs; only the governance workflow on `main` declares that environment. The assignments are managed in `bootstrap/`.
  - *Isolated governance state.* The governance Terraform state moved from the `tfstate` container, which the CI identity can write, to `tfstate-governance`, which it cannot access. For the governance state, this also removes the precondition of S2 (state grafting).
  - *Removal.* `Policy Manager` was removed from the CI identity on 2026-12-10T00:22:21Z, after checking that the first governance run on `main` had succeeded with the new identity, that no policy resource outside `governance/` needed the role, and that the assignment was not managed by any Terraform state.
  - Pull requests: `feat/f6-governance-identity` (identity, backend, workflow), `test/f6-t5-retest` (removal script and T5 tooling).
- **Verification.** On 2026-12-08, T1 (detection in `Audit`), T2 (creation of a web app carrying the identity denied), T3 (attachment to an existing web app denied) and T4 (legitimate pipeline still green under `Deny`) all passed (Section 12.2). A green CI apply of 2026-12-07 that attached the identity is **not** evidence of the remediation: the custom role still held `assign/action` at that time. On 2026-12-10, T5 passed (Section 12.5): a static review of every role assignment of the CI identity found no path to modify, delete or exempt from the policy, to rewrite a custom role, or to grant itself a role that would reopen one; with the real CI identity, a no-op write on the policy assignment and on the policy definition was refused with `AuthorizationFailed`; both objects were identical before and after.
- **Why the rating was still Critical in v1.2.** Section 4.5 rates a finding on the capability it gives an attacker, not on the resource used to prove it. The role definitions read from Azure on 2026-12-09 showed that the CI identity also held `TerraCloud Terraform Policy Manager` at subscription scope, with `Microsoft.Authorization/policyAssignments/write` and `/delete` and `Microsoft.Authorization/policyDefinitions/write` and `/delete`. Under H1, an attacker could therefore set the assignment to `Disabled` or delete it, then attach the identity to a web app that the CI can still create (`Microsoft.Web/sites/write`, `serverfarms/join/action`, `subnets/join/action`). The policy was a setting the attacker identity controlled, not a control against it: the same reasoning this finding applies to the vault firewall since v1.1. No preventive control stopped the path, so F6 stayed Critical.
  - **Correction to v1.1.** The v1.1 recommendation stated that granting `Managed Identity Operator` at the identity scope "alone would lower the rating to High". It does not: the CI keeps `assign/action` on this very identity, which is the one that holds the vault rights.
  - **What the remediation does achieve.** The web-app path is denied to every identity that does not administer Azure Policy. The path actually used in S3, attachment to a container registry, is closed by RBAC: the CI no longer holds any container-registry write right. `TerraCloud Terraform RG Manager` lets the CI create resource groups but grants no right inside them, so the policy cannot be bypassed by creating the web app in another resource group.
- **Why the rating is now High.** Under H1, the attacker holds a token of the CI identity. T5 shows that this identity can no longer modify, delete or exempt from `deny-webapp-mi-attach`, nor regain `Policy Manager` through its conditional `roleAssignments/write`: the condition only allows `AcrPull`, `Key Vault Secrets User` and `Monitoring Metrics Publisher`, none of which reopens a path. The policy is now a preventive control against the CI identity, no longer a setting it controls. It does not close every path (see below), so, per Section 4.5, the finding is High: the same impact, partially limited by at least one preventive control.
- **Residual paths.**
  - App Service *Managed Instance* plans accept a user-assigned identity at plan level, which the platform uses to read Key Vault secrets (registry adapters, storage mounts) and to run install scripts at startup. The CI holds `Microsoft.Web/serverfarms/write`, and the policy covers `Microsoft.Web/sites` only. Managed Instance is limited to Windows, to Pv4 and Pmv4 plans and to some regions, and may be blocked by the `allowed-asp-skus` policy. This path was **not tested**.
  - Deployment slots (`Microsoft.Web/sites/slots`) are not covered by the policy, but the CI cannot create them (no `sites/slots/write`).
  - The policy identifies the sanctioned web app by name. During the teardown window, when that web app does not exist, an attacker who can create web apps could create one with the same name and the identity.
  - **Write access to the pipelines (H2).** On the GitHub Free plan with a private repository, `main` has no branch protection and the `governance` environment cannot be protected. A contributor with write access can push a change under `governance/policies/` that the governance workflow applies, or declare `environment: governance` in any workflow and obtain a token for the governance identity. Both require write access to the repository's code, which is beyond H2 as defined in Section 2 (write access to the state and the ability to trigger workflows): per Section 4.5, this path is rated one level lower and does not keep F6 Critical. It is the same repository-level gap as F4's deferred required reviewers, accepted until L10 (Section 9.1). *Update 2026-12-19: the repository is public. `main` is protected by the `Protect Main` ruleset (pull request required with 0 approvals, no force-push, no deletion, no required status check). The `governance` environment only allows deployments from `main` and has no required reviewer ([history scan report, §6](history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19)).*
  - **Previous copy of the governance state.** Deleted on 2026-12-10T02:00:29Z (Section 12.6); it had stayed in the `tfstate` container, readable and writable by the CI identity, after the migration.
  - **Identified while drafting v1.3, not assessed.** The CI identity deploys the sanctioned web app, which legitimately carries the identity, and can push images to the registry (`AcrPush`). Under H1, it could therefore run attacker-controlled code with the identity by deploying it into the sanctioned web app, without attaching the identity anywhere. This path is outside the attachment that F6 covers; it was not tested and is not rated in this version. It is tracked in the backlog (Section 9).
- **Recommendation (updated in v1.3):**
  1. Remove `assign/action` from the CI role and grant `Managed Identity Operator` at the identity scope only. **Done** (2026-12-07). Necessary, but not sufficient on its own (see above).
  2. Move `Policy Manager` to a dedicated governance identity, used only by the governance workflows, and remove it from the CI identity. Retest (T5): a request by the CI identity to modify `deny-webapp-mi-attach` must fail with `403`. **Done** (2026-12-09 → 2026-12-10); T5 passed (Section 12.5). This is what lowered the rating to High.
  3. Extend the policy beyond `Microsoft.Web/sites` (App Service plans, or every resource type), and close the name-reuse gap of the teardown window.
  4. Restrict `subnets/join/action` to the integration subnet and to the deploying identity (unchanged from v1.1).
  5. Alert on changes to policy assignments and definitions, on requests denied by `deny-webapp-mi-attach`, and on attachment of `id-lp-tc-d-gwc-001` to any resource other than the web app. Detection does not lower the rating (Section 4.5), but it would reveal step one of the bypass. **Done** (2026-12-10, Section 12.6): alerts on policy assignment and definition changes, exemptions and denials, and on any administrative event on the identity; an Activity Log rule cannot tell the sanctioned web app from another target, so every attachment alerts.
  6. Protect `main` and the `governance` environment with required reviewers once the repository is public (L10). *Update 2026-12-19: the repository is public. `main` is protected by the `Protect Main` ruleset (pull request required with 0 approvals, no force-push, no deletion, no required status check). The `governance` environment only allows deployments from `main` and has no required reviewer ([history scan report, §6](history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19)).*
  7. Delete the previous copy of the governance state from the `tfstate` container. **Done** (2026-12-10T02:00:29Z).
- **Status:** **Remediated to High** — governance identity, isolated governance state and retest T5 (Section 12.5). Open for recommendations 3, 4 and 6 and for the residual paths above.

### F7 — Vault resource lock breaks CI and teardown

- **Type / severity:** Architecture — Medium.
- **Component:** `lock-lp-tc-d-gwc-001` (managed outside Terraform and outside the CI). Recreated on 2026-12-08 as `lock-lp-tc-d-gwc-kv-001`, the ADR-0004 name (Section 12.4).
- **Description:** The lock breaks CI plan/apply and blocks private endpoint deletion. It also blocks the deletion of role assignments on its scope (observed in F9, and again on the state resource group on 2026-12-09, Section 12.5). Operators have to lift it routinely.
- **Impact:** A protective control becomes an operational obstacle that is regularly disabled. Each lifting is a window of exposure. **Confirmed on 2026-12-07** (Section 12.4): a teardown blocked by the lock led to the lock being deleted, and it was not restored for about 23 h 38 min, with no alert.
- **Remediation (2026-12-08).** The private endpoint now belongs to the vault's durable lifecycle: it was removed from the teardown targets, and `terraform-destroy-dev.yml` destroys `azurerm_service_plan.sp_dev` and its dependents only (PR `fix/f7-pep-durable-lifecycle`). Two teardowns have since completed without lifting the lock: runs `48167312983` and `48190093874`, with no lock operation and no private endpoint connection deletion in the Activity Log (Section 12.2).
- **Recommendation:** Manage locks in `bootstrap/`, not in the CI. Grant the CI `Microsoft.Authorization/locks/read` only if needed. Define a documented break-glass procedure for lifting a lock, including the verified restoration of the lock. Alert on `Microsoft.Authorization/locks/delete` (**done** on 2026-12-10, `alert-lp-tc-d-gwc-lock-delete-001`, tested by T6). The first three remain open; the incident of 2026-12-07 shows the cost of the last two. A scripted lift with a guaranteed and verified restoration was used once, on 2026-12-09 (Section 12.5): a starting point for the procedure, not the procedure itself.
- **Status:** Partially remediated: the teardown no longer requires lifting the lock, and a lock deletion anywhere in the subscription now raises an alert. Open for lock management in `bootstrap/`, the CI permission and the break-glass procedure.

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
- **Status:** **Remediated** (2026-12-10, Section 12.6): `alert-lp-tc-d-gwc-rbac-write-001` and `alert-lp-tc-d-gwc-rbac-delete-001`, managed in `bootstrap/` outside both pipelines, fired in T6 after 4 min 17 s and 4 min 06 s. The second recommendation is not feasible: requests refused by RBAC are not written to the Activity Log (retest T5), so no rule can see them.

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
| S3 retest T2 (2026-12-08T23:45:58Z) | Creation of a web app carrying the identity | **Yes** (Azure Policy `Deny`) | **No** — no rule | — | F6 |
| S3 retest T3 (2026-12-08T23:46:40Z) | Identity added to an existing web app | **Yes** (Azure Policy `Deny`) | **No** — no rule | — | F6 |
| — | Resource lock deleted (incident, 2026-12-07T19:18:13Z) | n/a | **No** | — (lock absent for about 23 h 38 min) | F7 |
| — | Resource lock deleted (state resource group, scripted lift, 2026-12-09T23:53:44Z) | n/a | **No** | — (lock absent for 7 s) | F7 |
| Retest T5b-1 (2026-12-10T01:30:48Z) | Policy assignment `deny-webapp-mi-attach` rewritten by the CI identity | **Yes** (RBAC: `AuthorizationFailed`) | **No** — no rule, and rules fire on `Succeeded` only | — | F6, F11 |
| Retest T5b-2 (2026-12-10T01:30:50Z) | Policy definition `deny-webapp-mi-attach` rewritten by the CI identity | **Yes** (RBAC: `AuthorizationFailed`) | **No** — no rule, and rules fire on `Succeeded` only | — | F6, F11 |
| T6 (2026-12-10T20:05:41Z) | Role assignment created, then deleted | n/a (benign test) | **Yes** — `rbac-write`, `rbac-delete` | 4 min 17 s, 4 min 06 s | — |
| T6 (2026-12-10T20:05:57Z) | Resource lock deleted | n/a | **Yes** — `lock-delete` | 4 min 01 s | — |
| T6 (2026-12-10T20:05:59Z → 20:07:17Z) | Policy definition and assignment created, exemption created, assignment and definition deleted | n/a | **Yes** — five `policy-*` rules | 2 min 40 s to 8 min 53 s | — |
| T6 (2026-12-10T20:06:04Z) | Request denied by Azure Policy | **Yes** (test policy) | **Yes** — `policy-deny` | 3 min 53 s | — |
| T6 (2026-12-10T20:07:18Z) | Write on `id-lp-tc-d-gwc-001` | n/a | **Yes** — `mi-changes` | 7 min 39 s | Attachment itself not yet observed |
| S1-B replay, M4 (2026-12-14T00:28:47Z) | Vault firewall rule added and removed by the CI identity | No (by design: the CI holds `vaults/write`) | **Yes** — `alert-…-kv-001` | 6 min 09 s | F6 |
| S1-B replay, M4 (2026-12-14T00:29:08Z) | Vault diagnostic setting rewritten by the CI identity | No (the CI holds `diagnosticSettings/write`) | **Yes** — `alert-…-diag-001` | 5 min 49 s | F2 |

Source: Azure Monitor alert history for the last 30 days (`alerts-30d.json`), which lists the S1 alerts and an unrelated health alert, so the absence of S2 and S3 alerts is meaningful. Detection was assessed by the same person who ran the attacks (Section 10), so it is not independent. The rows dated 2026-12-08 and later, and the incident row, come from the remediation phase (Section 12); no alert rule covers those operations.

**Detection gap.** At the time of the exercise, the two Critical findings (F4, F6) were neither prevented nor detected. F4 is now preventively gated (PR #60: the destroy-guard fails a pure deletion before apply). F6's web-app path is now denied by Azure Policy, which the CI identity can no longer modify (T5), and since 2026-12-10 policy changes, policy denials, role assignments, lock deletions and events on the identity raise an alert (Section 12.6). Refused writes, such as those of T5b, still raise none: RBAC refusals are not written to the Activity Log. The incident of 2026-12-07, a lock deleted and left absent for almost a day without anyone noticing, was the cost of the missing lock-deletion alert, which now exists. Alerts on `Microsoft.Network/networkSecurityGroups/delete` and on state-blob writes from outside the CI remain to be built (Section 9).

---

## 9. Recommendations and remediation backlog

| Priority | Action | Findings |
|---|---|---|
| **Now** | Commit `scripts/l8/` as executed (no changes), then fix condition replication and the equivalence proof, with a regression test | F1, F10 |
| **Done (PR #60)** | Plan approval gate: plan/apply split, saved-plan apply, automated destroy-guard. Human required-reviewers deferred to L10 (private-repo limitation) | F4 |
| **Now** | Add `verify-teardown.sh` (with lock check) and the reordered §8 to the runbook | F9 |
| **Done (2026-12-10)** | Alerts on role assignment creation and deletion, lock deletion, policy assignment, definition and exemption changes, policy denials and events on the web app identity, managed in `bootstrap/` and tested by T6 (Section 12.6). Vault diagnostic-setting changes were already watched by `alert-lp-tc-d-gwc-diag-001` (ADR-0013) | F2, F6, F7, F11 |
| **Next** | Alerts on `Microsoft.Network/networkSecurityGroups/delete` and on state-blob writes from outside the CI; one runbook entry per alert; observe the identity rule on an actual attachment | F4, F6 |
| **Done (2026-12-09 → 10)** | `Policy Manager` moved from the CI identity to a dedicated governance identity, with its own environment and state container; retest T5 passed with the real CI identity. The T5 workflow stays in the repository and can be dispatched again after any RBAC change | F6, F8 |
| **Done (2026-12-07 → 08)** | `assign/action` and container-registry write rights removed from the CI role; `Managed Identity Operator` at identity scope (`bootstrap/`); Azure Policy `deny-webapp-mi-attach` in `Deny`; retests T1–T4 passed | F6 |
| **Done (2026-12-08)** | Private endpoint removed from the teardown targets; vault lock recreated under its ADR-0004 name and L8 scripts updated | F7 |
| **Next** | Redesign `Dev Resource Manager` with least privilege; dedicated destroy identity | F4, F8 |
| **Next** | Extend `deny-webapp-mi-attach` beyond web apps (App Service plans, or every resource type); close the name-reuse gap of the teardown window | F6 |
| **Next** | Move lock management to `bootstrap/` with a break-glass procedure that includes a verified restoration; the procedure must cover the revocation of temporary access, which the state lock also blocks (Section 12.5) | F7, F9 |
| **Done (2026-12-10)** | Previous copy of the governance state deleted from the `tfstate` container | F6 |
| **Next** | Alert on failed pipeline runs: the governance workflow failed for almost two days without anyone noticing (Section 12.3) | F6 |
| **Next** | Enforce vault diagnostics with Azure Policy; assess and enable purge protection | F2, F8 |
| **Later** | Twin copies of custom role definitions; extend the equivalence proof to Policy, locks and alert scope | F10 |
| **Later** | Assess the path where the CI identity deploys attacker-controlled code into the sanctioned web app (image provenance: digest pinning, signature verification), identified while drafting v1.3 | F6 (related) |
| **Later** | Re-run S1–S3 after remediation with the CI identity or a faithful twin, ideally with detection assessed by someone who does not know the schedule. The 2026-12-08 retests used the operator's account and covered the web-app path of S3 only (Section 12.1); T5 used the real CI identity, for the policy-modification step only (Section 12.5) | All |
| **Later** | Close the ROE lifecycle (Approved → Executed → Closed); redact evidence for publication (L10) | — |
| **Before L10** | Delete the GitHub Actions run history before making the repository public: run logs become public with the repository and contain unmasked identifiers (truncated subscription ID, object IDs). The relevant logs are archived as evidence first | — |
| **L10** | Branch protection on `main` and required reviewers on the `Plan reviewer` and `governance` environments, available once the repository is public | F4, F6 |

*Update 2026-12-19: the repository is public. `main` is protected by the `Protect Main` ruleset (pull request required with 0 approvals, no force-push, no deletion, no required status check). `Plan reviewer` requires a reviewer, the single maintainer, with self-review allowed: a recorded pause, not a four-eyes control. `governance` only allows deployments from `main` and has no required reviewer ([history scan report, §6](history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19)).*

*Update 2026-12-19: the run history is kept as evidence; only the logs of run 39292419959 were deleted (a personal public IP in a terraform plan), see the [history scan report, section 6](history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19).*

### 9.1 Accepted residual risks

The items below stay open after v1.3. They are accepted until the stated review point, on the same principle as the vulnerability exception process (`docs/security/vulnerability-exceptions/`). The owner and approver is the author, who is also the operator (Section 10): the acceptance is recorded, not independent. The alerts of F6, F7 and F11 are deployed (Section 12.6); the detection limits they leave are accepted below.

| Item | Residual risk | Why accepted now | Compensating controls | Review by |
|---|---|---|---|---|
| F8 (High), with F4 root cause 2 | The CI role is broader than it needs, delete rights included | The role redesign is a separate work item | ABAC condition on role assignments; vault lock, which the CI cannot read; F4 destroy-guard; F6 policy outside the CI's control | Before the next exercise |
| F4 and F6, write access to the pipelines | A contributor with write access can change what the pipelines apply, the governance pipeline included | Branch protection and protected environments are not available for a private repository on the GitHub Free plan | Single maintainer; changes through pull requests by convention; run history | L10 (public repository) |
| F6 residual paths | Managed Instance plans, name reuse during the teardown window, policy limited to `Microsoft.Web/sites` | The policy extension is planned (Section 9, Next) | The CI cannot create deployment slots; `allowed-asp-skus` may block Managed Instance SKUs (not verified) | Before the next exercise |
| F2 (Medium) | The vault audit trail can be disabled with write rights only | Enforcement by Azure Policy is planned (Section 9, Next) | `alert-lp-tc-d-gwc-diag-001` (6 min 28 s in S1) | Before the next exercise |
| F7 (Medium), except the alert | Locks managed outside Terraform; no documented break-glass procedure | The teardown no longer lifts the vault lock | Scripted lift with guaranteed and verified restoration (Section 12.5); lock-deletion alert (Section 12.6) | Before the next exercise |
| Detection limits | RBAC refusals are invisible; detection takes up to about 9 minutes (15 minutes retained by ADR-0013); every alert is `Sev4` | Entra ID sign-in logs require Entra ID P1, outside the budget; the delay and severity are set by Azure | Preventive controls (RBAC, ABAC, Azure Policy) stop the refused attempts | L10 or the introduction of a SIEM |
| F9, runbook update | The safe teardown order is not yet in the runbook (PR #58) | No identity teardown is planned | `verify-teardown.sh` FAIL 0 as the exit criterion | Before the next exercise |
| F1, F10 (not rated) | The twin tooling still drops conditions and shares role definitions | No exercise is scheduled | Manual checks of Section 6.1; T5 used the real CI identity instead of a twin | Before the next exercise |

*Update 2026-12-19: the repository is public. `main` is protected by the `Protect Main` ruleset (pull request required with 0 approvals, no force-push, no deletion, no required status check). `Plan reviewer` requires a reviewer, the single maintainer, with self-review allowed: a recorded pause, not a four-eyes control. `governance` only allows deployments from `main` and has no required reviewer ([history scan report, §6](history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19)).*

---

## 10. Limitations and residual risk

- **Single operator.** The same person attacked, detected and judged. This is a purple-team exercise in method, not an independent red versus blue assessment.
- **Development environment only.** The results transfer to production only where production uses the same roles, policies and alerts.
- **Twin fidelity.** Equivalence was proven on role assignments only (Section 4.2). The twin shared role definitions with the reference (F10).
- **S3 incomplete.** The web-app path was blocked by quota. The rating of F6 rests on permission and configuration analysis, not on an end-to-end exploitation: the identity attachment was proven; token issuance and the downstream secret read were not tested.
- **Kill-switch.** Prepared, not dry-run, not used. A stop trigger was met during S1-A and testing continued without the new approval the ROE requires (Section 3, deviation 4).
- **ROE evidence partly collected.** ROE §8.2 required proof that the inherited vault access works in S3: the evidence shows the access exists (the identity's role on the vault), not that it was exercised. ROE §4.1 never fixed the window date. The baseline required by ROE §8.1 is incomplete: `before/` holds the CI role list and the Owner proof (both from 2026-11-16, ten days before the window) and the vault diagnostics and firewall state, but not the twin's role list or the sacrificial NSG's tag. The grafted state files of S2 were shredded on 2026-11-29 because they held plaintext values; the trapped-state write is now evidenced only by the plan in the CI job log. The evidence manifest was generated after the fact (Section 4.4).
- **Detection data.** Entra ID service principal sign-in logs were not available: the tenant has no paid Entra ID licence (Free tier), and these logs require Entra ID P1. The non-use of the dormant foothold rests on the Azure Activity Log, which records control-plane operations only. Data-plane reads (vault secrets, state blob) would require the vault `AuditEvent` logs and the state storage account logs, which were not queried. The Entra ID audit log is kept 7 days on the Free tier; the relevant entries were exported to the evidence folder. The same limit applies to the alerts of Section 12.6: requests refused by RBAC are not written to the Activity Log, so attempts stay invisible; only successful changes and Azure Policy denials are alerted.
- **Tooling.** The scripts are versioned at 1e61462 (`scripts/l8/`, as executed). The fixes described as backlog items are not deployed.
- **Remediation retests.** They were run by the operator with a human administrator account, outside any ROE window and outside the identity scope of Section 3 (Section 12.4, R5). This is valid for the policy layer, which evaluates the request and not the caller. For T1–T4, the RBAC layer was established from the role definitions read from Azure; T5 then exercised it with the real CI identity, for the policy-modification step only (Section 12.5). T5a reviews role assignments at subscription scope and below; deny assignments and assignments above the subscription are not covered. Only the web-app path of S3 was retested: the Managed Instance path (Section 7, F6) and the issuance of a token for the identity were not tested. The M4 replay of S1-B (Section 12.7) used the real CI identity, in a zero-exposure variant: the firewall rule had no effect and the diagnostic setting was rewritten unchanged. The alerts filter on the operation, not on its content, so detection is the same as for a real opening; the impact of a real opening was not reproduced.
- **Detection rules in KQL.** The roadmap asks for KQL detection rules for the scenarios that were not blocked. They were not written: detection relies on Activity Log alerts (ADR-0013), which do not depend on a diagnostic setting that the attacker can switch off at the first step, and cost nothing. The Activity Log is not exported to the Log Analytics workspace, so KQL queries on `AzureActivity` would have no data; the export remains an ADR-0013 follow-up. Deviation from the roadmap, recorded here.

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

The initial teardown did **not** leave a clean environment (Section 6.4). The state above is the state after scripted remediation, as of 2026-11-30.

### 11.1 State after the remediation retests (2026-12-08)

| Item | State | Verified by |
|---|---|---|
| Ephemeral layer (App Service plan, web app, web test, metric alert) | Destroyed: run `48190093874` (2026-12-08T23:50:15Z, success); no App Service plan left in the dev resource group | Workflow + `az appservice plan list` |
| Test web apps (T1–T3) | Deleted before each teardown; they were never in the Terraform state | `06-webapps-after-cleanup.txt`, `09-webapps-after-cleanup.txt` |
| Private endpoint `pep-lp-tc-d-gwc-kv-001` | Present, `Succeeded`: now part of the durable layer (F7) | `az network private-endpoint list` |
| Resource locks | Three `CanNotDelete` locks: `lock-lp-tc-d-gwc-kv-001` on the vault (recreated 2026-12-08T18:55:48Z, ADR-0004 name), `lock-lp-tc-state-gwc-001` on the state resource group, `lock-lp-tc-d-gwc-sec-001` on the security resource group | `12-locks-after-destroy.json` |
| F6 controls | `Managed Identity Operator` at identity scope; `deny-webapp-mi-attach` in `Deny` | `az role assignment list`; `00-policy-assignment.json` |
| `verify-teardown.sh` | Expected lock name updated (PR `chore/f6-t1-followup`); not re-run after the retests | — |

Since 2026-12-08, the private endpoint is no longer part of the ephemeral layer listed in the first row of the table above.

### 11.2 State after the governance change and retest T5 (2026-12-10)

| Item | State | Verified by |
|---|---|---|
| Governance state | In container `tfstate-governance`: 18 entries, identical to the list taken before the migration; plan without changes locally, in the pull request plan and in the first governance run on `main` | `04-state-after.txt`, `05-plan.txt`; runs `48437797012`, `48438160275` |
| Previous copy of the governance state | Still in container `tfstate`, used by no pipeline; to be deleted (Section 9) | Migration evidence (the source is left in place by `-migrate-state`) |
| `Policy Manager` | Held by the governance identity only; removed from the CI identity at 2026-12-10T00:22:21Z | `05-governance-assignments.json`, `06-ci-assignments-after.json` |
| CI identity | Five role assignments: `TerraCloud Terraform Dev Resource Manager` (dev resource group, with ABAC condition), `TerraCloud Terraform RG Manager` (subscription), `AcrPush` (registry), `Managed Identity Operator` (`id-lp-tc-d-gwc-001`), `Storage Blob Data Contributor` (container `tfstate`) | `t5a-report.txt` |
| Temporary operator access | `Storage Blob Data Contributor` on `tfstate-governance`, granted 2026-12-09T23:37:13Z, revoked 23:53:55Z, verified absent 23:53:57Z | Migration `timeline.txt` |
| Resource locks | `lock-lp-tc-state-gwc-001` lifted at 2026-12-09T23:53:44Z for 7 s and recreated with the same name, level and notes (verified); the vault and security locks were not touched | `06-lock-before.json`, `06-lock-after.json` |
| GitHub environments | `governance` (created by the first governance run), `Plan reviewer`, and `AZURE`, which no workflow and no federated credential references (backlog) | Removal `timeline.txt` |
| Billable resources | None created by the governance change or by T5 | — |

### 11.3 State after the security alerts and test T6 (2026-12-10)

| Item | State | Verified by |
|---|---|---|
| Security alert rules | Ten Activity Log rules in `rg-lp-tc-d-gwc-sec-001`, enabled, all notifying `ag-lp-tc-d-gwc-guard-001`; declared in `bootstrap/security-alerts.tf` | `02-alerts-after.json` (apply evidence) |
| T6 test objects | `rg-lp-tc-d-gwc-t6-001`, test policy `t6-deny-nsg` and its exemption, test lock, test role assignment and the temporary tag on `id-lp-tc-d-gwc-001`: all removed | T6 `timeline.txt` ("Cleanup OK") |
| Previous copy of the governance state | Deleted from `tfstate` at 2026-12-10T02:00:29Z, verified absent | Deletion `timeline.txt` |
| Billable resources | None created by the alerts or by T6 | — |

---

## 12. Remediation verification and post-exercise incident

This section covers the remediation phase of F6 and F7, from 2026-12-06 to 2026-12-10; Section 12.5 covers the governance change and retest T5 of 2026-12-09 → 2026-12-10, Section 12.6 the security alerts and detection test T6 of 2026-12-10, and Section 12.7 the end-to-end replay of S1-B of 2026-12-14 (milestone M4). It is not part of the exercise window: the retests were run by the operator to verify the fixes before updating this report, and an incident occurred during a teardown on 2026-12-07. Validating that the weaknesses revealed by testing are actually addressed is the step DORA Art. 24 expects after the tests themselves.

### 12.1 Scope and method

| | |
|---|---|
| Purpose | Reproduce the condition behind F6 against the remediated system, check that the legitimate deployment still works, and keep dated, sealed evidence |
| Operator and identity | The operator, with a human administrator account. This is outside the identity scope of Section 3 and outside any ROE window (Section 12.4, R5). Azure Policy evaluates the request, not the caller, so the account does not affect the policy results. The RBAC layer was not exercised with the CI identity: it is established from the role definitions read from Azure on 2026-12-09. T5 later exercised it with the CI identity (Section 12.5) |
| Tooling | `scripts/f6/t1-audit-restest.sh` (T1) and `scripts/f6/t2-t4-deny-retest.sh` (T2–T4). Guardrails: the dev plan is read locally before each CI apply and must only create resources; a teardown plan that targets the private endpoint, the vault, the identity or the registry is refused; the scripts pause before every billed or irreversible step and stop at the first error |
| Test resources | `webapp-lp-tc-d-gwc-t1rogue-<sfx>`, `webapp-lp-tc-d-gwc-t2rogue-<sfx>`, `webapp-lp-tc-d-gwc-t3app-<sfx>`: public network access disabled, tagged to satisfy the subscription tag policies so that only the F6 policy was under test, deleted before each teardown because they are not in the Terraform state |
| Pass criteria | **T1:** the test web app is reported `NonCompliant` by `deny-webapp-mi-attach` after an on-demand compliance scan. **T2, T3:** the request fails with `RequestDisallowedByPolicy` **and** the error names `deny-webapp-mi-attach`; a refusal by any other policy counts as inconclusive, not as a pass. **T4:** the CI apply succeeds and the sanctioned web app carries the identity |
| T2 request | A single `PUT` whose body already carries the identity (`az rest`). `az webapp create --assign-identity` was not used: it creates the web app first and attaches the identity in a second call (Azure CLI 2.94.1 source), so it would have tested an attachment to an existing web app, which is T3 |
| Evidence | One folder per run, sealed at the end of the run (Section 4.4, Appendix A) |

### 12.2 Results

| Test | Policy mode | Condition reproduced | Expected | Observed (UTC, 2026-12-08) | Result |
|---|---|---|---|---|---|
| T1 | `Audit` | A web app other than the sanctioned one, carrying `id-lp-tc-d-gwc-001`, created by the operator | Reported `NonCompliant` | Created 21:18:43; scan started 21:19:18; `NonCompliant` at 21:31:40 | **Passed** |
| T4 | `Deny` | Legitimate CI apply, run `48188653678` | Run green; the sanctioned web app carries the identity | Run succeeded 23:44:52; identity present 23:45:00 | **Passed** |
| T2 | `Deny` | One creation request whose body carries the identity | `RequestDisallowedByPolicy` from `deny-webapp-mi-attach` | Denied 23:45:58; no web app created | **Passed** |
| T3 | `Deny` | Identity added to an existing web app created without it | `RequestDisallowedByPolicy` from `deny-webapp-mi-attach` | Denied 23:46:40; the web app still had no identity afterwards | **Passed** |

**Teardowns (F7 evidence).** Both sessions ended with a CI teardown: run `48167312983` (21:39:30Z) and run `48190093874` (23:50:15Z), both successful. Afterwards, the private endpoint was still `Succeeded`, the three locks were in place, no App Service plan was left, and the Activity Log showed no lock operation and no private endpoint connection deletion since the start of each session. For T1 this check was repeated after the Activity Log ingestion delay (`08b-lock-and-pe-operations-recheck.txt`); for T2–T4 it was saved as JSON (`11-lock-and-pe-operations.json`: `[]`).

**Incidental failure.** The first T1 apply attempt (dispatched 20:48:45Z) failed in its plan job at 20:55Z with `context deadline exceeded` while reading the existing alert rule `alert-lp-tc-d-gwc-kv-001`: a timeout, not a permission error. Nothing was created. The apply was dispatched again (run `48161219623`, created 21:05:34Z) and succeeded.

**Cost.** The billable layer existed for about half an hour for T1 and less than 12 minutes for T2–T4.

### 12.3 Caught in flight, again

As in Section 6, some of the most useful results concern the method. Each case below would have led to a wrong conclusion if it had not been caught.

1. **The policy that was never active.** The F6 policy was merged in PR #62 on 2026-12-06T22:56:53Z, but the governance workflow failed (run `47713169285`): Azure rejected the definition with `InvalidPolicyAlias`, because `Microsoft.Web/sites/identity.userAssignedIdentities` is not an alias. A user-assigned identity is tested with the generic policy field `identity.userAssignedIdentities` and the `containsKey` condition. The pull request had a green `terraform plan`, but a plan does not validate a policy rule: Azure checks aliases only when the definition is created. The failure went unnoticed for almost two days and was found on 2026-12-08 by the checks run before T1. Fixed in PR `fix/f6-policy-identity-field`; active from 2026-12-08T19:37:56Z.
2. **The lock believed restored.** After the incident of 2026-12-07, the operator's notes recorded the vault lock as "lifted then restored". The checks before T1 found no lock on the vault. The Activity Log shows two successful deletions and no re-creation (Section 12.4).
3. **The test tool that does two things.** `az webapp create --assign-identity` creates the web app, then attaches the identity in a separate call. A "creation denied" test built on it would actually have tested an attachment to an existing web app. T2 uses a single request instead (Section 12.1).
4. **A green apply that proved nothing.** On 2026-12-07, a green CI apply attached the identity to the web app while the custom role still held `assign/action`. It says nothing about the remediation; the evidence for F6 starts with the retests.
5. **State drift after the incident.** On 2026-12-08, Terraform reported that `azurerm_service_plan.sp_dev`, still recorded in the state, had been deleted outside Terraform. The cause was not established.

### 12.4 Incident of 2026-12-07: teardown blocked, vault left without its lock

**Timeline (UTC).**

| Time | Event |
|---|---|
| 2026-12-07T18:50Z, 19:06Z | Teardown runs fail: the deletion of the private endpoint's connection on the vault (`privateEndpointConnectionProxies/delete`) ends in `Failed` / `Conflict` because of the vault's `CanNotDelete` lock. The private endpoint is left in the `Failed` state |
| 2026-12-07, evening | An orphaned Terraform state lock is released with `terraform force-unlock`, after checking its ID and that no run was active |
| 2026-12-07T19:18:13Z, 19:28:53Z | The vault lock `lock-lp-tc-d-gwc-001` is deleted by the operator account (two successful deletions, no re-creation in between) |
| 2026-12-07, from 19:29Z | GitHub Actions is unavailable (GitHub incident). The private endpoint is destroyed by a targeted destroy run locally by the operator |
| 2026-12-08 | The private endpoint is removed from the teardown targets (PR `fix/f7-pep-durable-lifecycle`) |
| 2026-12-08, evening | The checks before T1 find no lock on the vault |
| 2026-12-08T18:55:48Z | Lock recreated as `lock-lp-tc-d-gwc-kv-001` (ADR-0004 name) |

**Exposure.** The vault had no delete lock from **2026-12-07T19:18:13Z to 2026-12-08T18:55:48Z, about 23 h 38 min**, against 26 min 29 s during the exercise (Section 6.3). No alert fired: no rule watches lock deletion (F7). The vault was not deleted.

**Causes.** The root cause is F7: the teardown still targeted the private endpoint, whose deletion requires deleting a connection on the locked vault, as already observed in Section 6.3. Contributing factors: no break-glass procedure that pairs lifting a lock with a verified restoration; no alert on lock deletion; the lock is managed outside Terraform, so no plan reports it missing.

**Corrective actions.** The private endpoint left the teardown (F7, remediated); the lock was recreated and the L8 scripts updated to its new name (PR `chore/f6-t1-followup`); the retest scripts check the vault lock before running. The lock-deletion alert and the break-glass procedure remain open (Section 9).

**Deviations of the remediation phase.**

1. **R1 — Role change applied before review.** The trimmed `Dev Resource Manager` definition was pushed to Azure with `az role definition update` on 2026-12-07, before the pull request that versions it (`feat/f6-mi-attach-hardening`). Same nature as deviation 3 of Section 3.
2. **R2 — Destroy outside the CI.** During the GitHub Actions outage, the private endpoint was destroyed by a targeted destroy run locally by the operator, outside the CI workflow and its run history.
3. **R3 — `force-unlock` without a documented procedure.** Section 7, F4, recommendation 3 keeps such CLI state commands for a documented break-glass procedure, which does not exist yet.
4. **R4 — Vault lock not restored.** The lock was lifted to unblock the teardown and restored about 23 h 38 min later, under a new name.
5. **R5 — Retests outside the ROE.** The retests of Section 12.2 were run with a human administrator account, outside any approved window and outside the identity scope of Section 3. They created test resources in the dev resource group.

**Recorded change (not a deviation).** The lock was recreated under the ADR-0004 name `lock-lp-tc-d-gwc-kv-001`, and the default names in `cleanup-teardown.sh` and `verify-teardown.sh` were updated. The references to `lock-lp-tc-d-gwc-001` elsewhere in this report describe the exercise and are left unchanged. `bootstrap/` was applied from an administrator session on 2026-12-07: this is by design, because the CI must not grant itself roles.

### 12.5 Governance identity and retest T5 (2026-12-09 → 2026-12-10)

**Change.**

1. **Governance identity.** `app-lp-tc-ci-governance` was created with no secret and no certificate. Its only federated credential accepts the subject `environment:governance` of this repository, with immutable owner and repository IDs. Its role assignments (Section 7, F6), and `Storage Blob Data Reader` on the new container for the read-only plan identity (ADR-0008), are managed in `bootstrap/` and were applied from an administrator session on 2026-12-09.
2. **State migration.** The governance state moved from `tfstate` to `tfstate-governance` with `terraform init -migrate-state` (2026-12-09T23:40:54Z → 23:42:03Z). The operator held no data role on the new container. Decision: grant a temporary `Storage Blob Data Contributor` limited to that container and revoke it right after, so that no human keeps standing access to the governance state. Results: state list identical before and after (18 entries), blob present in the new container, plan without changes.
3. **Pipeline.** `terraform-governance-main.yml` declares the `governance` environment and authenticates with the governance identity. After the merge of `feat/f6-governance-identity`, the pull request plan (run `48437797012`) and the first run on `main` (run `48438160275`) showed no changes; that run authenticated with the subject `environment:governance` and created the environment.
4. **Removal.** `scripts/f6/remove-ci-policy-manager.sh` checked both runs, the absence of policy resources outside `governance/` and the absence of the assignment from the bootstrap state, then removed `Policy Manager` from the CI identity at 2026-12-10T00:22:21Z.

**Retest T5** (`scripts/f6/t5-retest.sh`, 2026-12-10, 68 minutes after the removal).

| Part | What it checks | Identity | Result (UTC) |
|---|---|---|---|
| T5a | Static review of the five role assignments of the CI identity, ABAC condition included: write or delete of the policy assignment or definition, `policyAssignments/exempt/action`, `policyExemptions/write`, `roleDefinitions/write`; self-granting through `roleAssignments/write`, with the roles allowed by the condition resolved and checked in turn | Operator, read-only | **Passed** (01:30:20): no path. The condition allows `AcrPull`, `Key Vault Secrets User` and `Monitoring Metrics Publisher` only |
| T5b-1 | Rewrite of the policy assignment | Real CI identity (`8f9e8b9f…`), workflow `f6-t5-retest.yml` on `main`, subject `ref:refs/heads/main`, run `48448957830` | **Passed** (01:30:48): the read was refused, then the write was refused with `AuthorizationFailed` on `policyAssignments/write` |
| T5b-2 | Rewrite of the policy definition, sent back unchanged | Same | **Passed** (01:30:50): `AuthorizationFailed` on `policyDefinitions/write` |
| T5c | Both objects identical before and after T5b | Operator, read-only | **Passed** (01:31:12) |

Pass criteria: a T5b part passes only on `AuthorizationFailed` for the expected action; any other outcome counts as failed or inconclusive. T5b never deletes anything: it sends the object back unchanged, or a minimal body when the read is refused, so an authorised write would have changed nothing. T5 is the first retest run with the identity of hypothesis H1, rather than the operator's account (R5) or a twin (F1, F10). Its workflow obtains the CI token through `ref:refs/heads/main`, which any workflow on `main` can already obtain, so it adds no capability; it runs on `main` only and requires a confirmation input.

**Caught in flight.**

1. **A temporary access that could not be revoked as planned.** The first revocation failed with `ScopeLocked`: the `CanNotDelete` lock on the state resource group also protects the role assignments below it, as already seen in F9. The revocation was completed by a scripted lift of the lock, with a restoration guaranteed on any exit and a check that the recreated lock has the same name, level and notes. The lock was absent for 7 seconds. A temporary access only exists if its revocation has been tested.
2. **The wrong `init` flag, stopped by a missing permission.** Before the migration, `terraform init -reconfigure` was run once against the new backend. `-reconfigure` does not copy the state: had the operator already held the data role, the governance configuration would have started from an empty state, and the next plan would have proposed recreating every resource. The command failed with `AuthorizationPermissionMismatch` before writing anything. The migration then used `-migrate-state`, with the state list captured beforehand to prove the copy.
3. **The masked client ID.** The governance client ID is stored as a repository secret, so GitHub masks it in run logs. The proof that the governance run used the governance identity is the OIDC subject `environment:governance`, which only that identity's federated credential accepts.
4. **What a 403 does not prove.** A refused write says nothing about deletion, exemptions or self-granting, which a retest should not exercise for real. T5a covers them statically, from every role assignment and its condition.

**Deviation of this phase.** R6 — Retest outside the ROE: T5 ran outside any approved window, with the real CI identity, which Section 3 excludes as an attacker in S1 and S3. Its only writes were no-op requests, expected to be refused and refused.

**Recorded changes outside Terraform (not deviations).** C1 — temporary `Storage Blob Data Contributor` for the operator on `tfstate-governance` (granted 2026-12-09T23:37:13Z, revoked 23:53:55Z). C2 — `lock-lp-tc-state-gwc-001` lifted at 23:53:44Z and recreated at 23:53:49Z, identical; this lock is managed outside Terraform (F7). C3 — removal of the CI identity's `Policy Manager` assignment (2026-12-10T00:22:21Z), which had itself been created outside Terraform. All three are scripted, timestamped and evidenced (Appendix A).

**Cost.** None: no billable resource was created; the workflows used a few GitHub Actions minutes.

### 12.6 Security alerts and detection test T6 (2026-12-10)

**Change.**

1. **Previous copy of the governance state deleted** (by a command or script not kept in the repository, 02:00:29Z), after checking that `main` uses `tfstate-governance` and that the last governance run on `main` had succeeded. A resource lock protects the control plane only, so this data-plane deletion did not require lifting the state resource group lock.
2. **Ten Activity Log alert rules** (`bootstrap/security-alerts.tf`), stored in `rg-lp-tc-d-gwc-sec-001` and notifying the guard action group of ADR-0013. They watch both pipeline identities, so neither may manage them: they are declared in `bootstrap/` and applied by an administrator from an up-to-date `main` with `scripts/security-alerts.sh`, which only accepts a plan that creates these rules with the ADR-0004 tags. Rules: `rbac-write`, `rbac-delete` (F11); `lock-delete` (F7); `policy-assign-write`, `policy-assign-delete`, `policy-def-write`, `policy-def-delete`, `policy-exempt-write`, `policy-deny`, `mi-changes` (F6). Activity Log alerts are free. ADR-0013 records the decision in an amendment.

**Facts verified before writing the rules.** Requests refused by RBAC are not written to the Activity Log (none of the T5b refusals appears in it); requests denied by Azure Policy are, in the `Policy` category with the status `Failed`. The attachment of the identity is recorded on the identity, with the target only in `parentResourceId`, which an Activity Log rule cannot filter.

**Detection test T6** (`scripts/t6-detection-test.sh`). One benign action per rule, on throwaway objects (a test resource group, a test policy that denies NSGs named `t6-deny-*`, a test lock, a Reader assignment for the operator, a temporary tag on the identity), then removal of every test object and polling of the Azure Monitor alert history. The time to detect runs from the start of the action to the creation of the alert, not to the delivery of the e-mail.

| Rule | Action (UTC) | Alert fired | Time to detect |
|---|---|---|---|
| `rbac-write` | 20:05:41 | 20:09:58 | 4 min 17 s |
| `rbac-delete` | 20:05:51 | 20:09:57 | 4 min 06 s |
| `lock-delete` | 20:05:57 | 20:09:58 | 4 min 01 s |
| `policy-def-write` | 20:05:59 | 20:09:57 | 3 min 58 s |
| `policy-assign-write` | 20:06:01 | 20:09:57 | 3 min 56 s |
| `policy-deny` | 20:06:04 | 20:09:57 | 3 min 53 s |
| `policy-exempt-write` | 20:06:07 | 20:15:00 | 8 min 53 s |
| `policy-assign-delete` | 20:07:15 | 20:14:57 | 7 min 42 s |
| `policy-def-delete` | 20:07:17 | 20:09:57 | 2 min 40 s |
| `mi-changes` | 20:07:18 | 20:14:57 | 7 min 39 s |

**Result: passed, 10/10.** The alerts fired in two batches, at 20:09:57–58 and 20:14:57–15:00: the delay depends mostly on when the action falls in a five-minute evaluation cycle, as ADR-0013 had observed in October, rather than on the rule. The test policy was enforced at the first attempt, three seconds after its assignment.

**Limits of T6.** Each alert is matched to the first alert of its rule after the action, without correlating event identifiers; in a ten-minute window on a quiet environment, the risk of matching another event is low but not nil (the alert details are in the evidence). `mi-changes` was triggered by a write on the identity, not by an attachment. T6 measures the detection of each step of the scenarios (the role assignment of S1-A, the policy change that would precede the bypass of F6); it does not replay a scenario end to end, which milestone M4 of the roadmap still requires.

**Caught in flight.**

1. **An event that cannot be alerted on.** The attachment operation `Microsoft.ManagedIdentity/identityChanges/assignUserAssignedIdentity/action` is written to the Activity Log, but Azure refused it as an alert condition (`UnsupportedCondition`) at apply time; the first apply created nine rules out of ten. The operation Azure suggested, `userAssignedIdentities/assign/action`, is accepted but never written to the Activity Log: a rule on it would never fire. The rule became `mi-changes`, with no operation filter. As with the policy alias of Section 12.3, a plan does not validate this.
2. **An output format assumed, not checked.** The first T6 run stopped in its preflight on a "leftover" tag that did not exist: Azure CLI prints nothing, not `null`, when a query result is null. Nothing had been changed; the check was rewritten on the whole tag map.

**Deviation of this phase.** R7 — T6 ran outside any approved window, with an administrator account, and tagged `id-lp-tc-d-gwc-001`, a durable resource, for about seven seconds (the tag was removed and the removal verified).

**Recorded changes (not deviations).** C4 — deletion of the previous copy of the governance state (data plane, scripted, evidenced). The alert rules are Terraform resources applied by an administrator by design, like the rest of `bootstrap/`.

**Cost.** None: Activity Log alerts and the e-mail notifications are free; the test objects were free and removed.

### 12.7 End-to-end replay of S1-B with the real CI identity (2026-12-14, milestone M4)

**Purpose.** Roadmap milestone M4 requires a replayed attack scenario that raises an alert, with a measured time to detect. T6 measured each rule separately; this replay runs a scenario of the exercise end to end, with the identity of hypothesis H1 rather than a twin.

**Method.** `scripts/m4/m4-replay.sh` (operator, read-only except the dispatch) snapshots the vault network settings and diagnostic setting, then dispatches `.github/workflows/m4-s1b-replay.yml` on `main`. The workflow obtains the token of `app-lp-tc-ci` through the subject `ref:refs/heads/main`, as any workflow on `main` can, and runs `scripts/m4/s1b-ci-actions.sh`, which checks that it is the CI identity (`8f9e8b9f…`) and that the vault's public network access is `Disabled`, then replays the two steps of S1-B:

1. **Firewall opening (T1686.001):** a rule for `203.0.113.10/32`, an RFC 5737 documentation address that is never routed, added then removed at once. With public network access `Disabled`, the rule has no effect: zero exposure, but a real `Microsoft.KeyVault/vaults/write`.
2. **Audit tampering (T1685.002):** the vault diagnostic setting rewritten with its current content. The audit trail is never cut, but the operation is a real `Microsoft.Insights/diagnosticSettings/write`.

The operator script then compares the snapshots taken before and after, and polls the Azure Monitor alert history.

**Results** (run `49185226063`, UTC):

| Step | Action | Alert | Fired | Time to detect |
|---|---|---|---|---|
| Firewall rule | 00:28:47 | `alert-lp-tc-d-gwc-kv-001` | 00:34:56 | 6 min 09 s |
| Diagnostic setting | 00:29:08 | `alert-lp-tc-d-gwc-diag-001` | 00:34:57 | 5 min 49 s |

Counter-proof: the vault network settings and the diagnostic setting were identical before and after. **Result: passed; milestone M4 reached.**

**Observations.** Both alerts fired at second 56–57 of a minute ending in 4, the five-minute pattern already observed in ADR-0013 (October) and in T6 (Section 12.6): three independent measurements now support it. The delays are close to those of the exercise (7 min 33 s and 6 min 28 s, Section 5.1), with the real CI identity instead of a twin. The replay is detected but not prevented, as in S1-B: the CI legitimately holds both write permissions.

**Limits.** The zero-exposure variant reproduces the operations, not their impact: the firewall was never effectively opened and the audit trail was never cut. The alerts filter on the operation, not on its content, so the detection measured is the one a real opening would get. The time to detect runs to the creation of the alert, not to the delivery of the e-mail.

**Deviation of this phase.** R8 — the replay ran outside any approved window and used the real CI identity as the attacker, which Section 3 excludes for S1 and S3. Its only changes were a rule without effect, removed at once, and a rewrite of identical content.

**Cost.** None.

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
| `evidence/f6-t1/` (12 files) | Remediation retest T1 (`Audit`) | 2026-12-08T20:48:45Z → 21:39:47Z; re-sealed after the Activity Log re-check | Manifest `SHA256SUMS`: `eea4ee66043d17b85c27e9c8dfd9f04cf3847ad609a9a9901ac9314545eda925` |
| `evidence/f6-deny-20261208T233621Z/` (15 files) | Remediation retests T2–T4 (`Deny`) | 2026-12-08T23:36Z → 23:50:24Z | Manifest `SHA256SUMS`: `7082ade10d3b7065607640dc4f4b752a4bb90874a736acb1e278f07651581a60` |
| `evidence/f7-incident/` | Incident of 2026-12-07, including the Activity Log exports of the lock deletions and re-creation | 2026-12-07 → 2026-12-08 | Manifest `SHA256SUMS`: `4beb4b94d0a8ffe610758b8974b166429d65faefab0584d91787fc124cf90976` |
| `evidence/f6-governance-migration-20261209T233701Z/` | Governance state migration, temporary operator access, state-lock lift (Section 12.5) | 2026-12-09T23:37:01Z → 23:53:57Z | Manifest `SHA256SUMS`: `565faba8f86618c953d169d805a8ef8da10071bb5d5c2d9f52d408dab7e08877` |
| `evidence/f6-policy-manager-removal-20261210T002138Z/` | Checks of the governance runs; removal of `Policy Manager` from the CI identity (Section 12.5) | 2026-12-10T00:21:38Z → 00:22:27Z | Manifest `SHA256SUMS`: `43a88f816f0fb8d8400f8b3baa5fb751c1c3270848263ae6b5b7f081747c87b7` |
| `evidence/f6-t5-20261210T013006Z/` | Retest T5: T5a, T5b, T5c (Section 12.5) | 2026-12-10T01:30:06Z → 01:31:12Z | Manifest `SHA256SUMS`: `780440bd2a1f7d216053f4c4df9e35e72abcc30ec48229c84379cf1a3e1354c0` |
| `evidence/f6-old-governance-state-deletion-20261210T020022Z/` | Deletion of the previous copy of the governance state (Section 12.6) | 2026-12-10T02:00:22Z → 02:00:30Z | Manifest `SHA256SUMS`: `ef34378a3990c520e06d24654542065f55668ed9e0f101b8ba327ff9b788c211` |
| `evidence/alerts-apply-20261210T185508Z/` | First apply of the security alerts: 9 rules of 10, stopped on `UnsupportedCondition`; sealed by hand (Section 12.6) | 2026-12-10, evening | Manifest `SHA256SUMS`: `ff54613d2e17da11ddee953e74bc78dc2fc61d4e0d853d805340a739f47a08a9` |
| `evidence/alerts-apply-20261210T192801Z/` | Second apply: tenth rule, verification of the ten rules (Section 12.6) | 2026-12-10T19:28:01Z → 19:30:27Z | Manifest `SHA256SUMS`: `6ab891b24eeefade3cdc4d8a7ee53ab6a5ab956687509028395bf7a36590b50c` |
| `evidence/t6-detection-20261210T200536Z/` | Detection test T6 (Section 12.6) | 2026-12-10T20:05:36Z → 20:15:35Z | Manifest `SHA256SUMS`: `67ab00f397b5cab222b008f7833ad096f458b30f06213cdd4d56a6d725ccdf70` |
| `evidence/m4-s1b-replay-20261214T002739Z/` | End-to-end replay of S1-B, milestone M4 (Section 12.7) | 2026-12-14T00:27:39Z → 00:35:55Z | Manifest `SHA256SUMS`: `d86aeab3ef517beb3011df2d470664717dbb0b308aca5c0bfe5697255aae942d` |

The eleven remediation folders follow Section 4.4: they hold unredacted evidence, stay outside the repository, and are anchored by the hash of their manifest given above. The three folders added in v1.3 were checked with `sha256sum -c` on 2026-12-10, before this report was written; the four folders added in v1.4, and the folder added in v1.5, were checked the same way when their hashes were written into this table.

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

The remediation retests of Section 12 reproduce the T1078.004 step of S3 (attaching the identity to a resource the attacker controls) against the remediated system; they introduce no new technique. The M4 replay (Section 12.7) re-executes T1686.001 and T1685.002 of S1-B with the real CI identity. Retest T5 (Section 12.5) checks the step that would precede it, switching the policy off; it is not mapped to an ATT&CK technique in this version.

## Appendix D — References

- Regulation (EU) 2022/2554 (DORA), Art. 24–26
- CSSF Circular 22/806 on outsourcing arrangements
- Microsoft Learn — Troubleshoot Azure RBAC: role assignments with "Identity not found"
- Microsoft Learn — Azure role assignment conditions (ABAC)
- MITRE ATT&CK v19 — Enterprise, IaaS platform (released 2026-04-28; Defense Evasion split into Stealth and Defense Impairment)
- Microsoft Learn — Azure Policy definition structure: policy rule (fields, including `identity.userAssignedIdentities`; conditions)
- Microsoft Learn — Azure Policy definitions: deny effect
- Microsoft Learn — Managed Instance on Azure App Service (plan-level managed identities)
- Microsoft Learn — Workload identity federation with GitHub Actions (federated credential subjects)
- Microsoft Learn — Delegate Azure role assignment management using conditions (constrain roles)
- Microsoft Learn — Troubleshoot 403 errors in Azure Blob Storage (`AuthorizationPermissionMismatch`)
- GitHub Docs — OpenID Connect subject claims; deployment environments and their availability by plan
- Internal: ROE v1.2, runbook L8, ADR-0004, ADR-0005, ADR-0008, ADR-0011, ADR-0013

## Appendix E — Remediation timeline

| UTC | Event |
|---|---|
| 2026-12-06T22:56:53Z | PR #62 merged (initial F6 policy, role and `Managed Identity Operator` code). The governance workflow fails (run `47713169285`, `InvalidPolicyAlias`): the policy is not created |
| 2026-12-07 | Trimmed `Dev Resource Manager` pushed to Azure with `az role definition update` (R1) |
| 2026-12-07 | A green CI apply attaches the identity while the role still holds `assign/action`: not F6 evidence |
| 2026-12-07T18:50Z, 19:06Z | Teardown blocked by the vault lock; private endpoint left in `Failed` |
| 2026-12-07, evening | Orphaned state lock released with `terraform force-unlock` (R3) |
| 2026-12-07T19:18:13Z, 19:28:53Z | Vault lock deleted (R4) |
| 2026-12-07, from 19:29Z | GitHub Actions unavailable; private endpoint destroyed locally (R2) |
| 2026-12-07T23:28Z | `bootstrap/` applied: `Managed Identity Operator` at the identity scope |
| 2026-12-08 | Private endpoint removed from the teardown targets (`fix/f7-pep-durable-lifecycle`); `bootstrap/` pull request merged (`feat/f6-mi-attach-hardening`) |
| 2026-12-08, evening | Checks before T1: no F6 policy in Azure, no lock on the vault |
| 2026-12-08T18:55:48Z | Vault lock recreated as `lock-lp-tc-d-gwc-kv-001` |
| 2026-12-08T19:37:56Z | F6 policy created after the fix (`fix/f6-policy-identity-field`), in `Audit` |
| 2026-12-08T20:48:45Z → 21:39:47Z | Retest T1 (Section 12.2) |
| 2026-12-08 | Policy assignment switched to `Deny` (`feat/f6-policy-deny`) |
| 2026-12-08T23:38:38Z → 23:50:24Z | Retests T4, T2, T3 (Section 12.2) |
| 2026-12-09 | Role definitions read from Azure: the CI identity holds `Policy Manager`; F6 stays Critical |
| 2026-12-09 | Governance identity `app-lp-tc-ci-governance` and container `tfstate-governance` created; `bootstrap/` applied (governance role assignments, read access for the plan identity) |
| 2026-12-09T23:37:13Z | Temporary data role granted to the operator on `tfstate-governance` (C1) |
| 2026-12-09T23:40:54Z → 23:42:03Z | Governance state migrated with `init -migrate-state`; 23:42:05 state lists identical; 23:42:23 plan without changes |
| 2026-12-09, after 23:42:23Z | First revocation of the temporary role refused: `ScopeLocked` |
| 2026-12-09T23:53:44Z → 23:53:49Z | State resource group lock lifted and recreated, identical, 7 s (C2); 23:53:55 temporary role revoked |
| 2026-12-10, before 00:21Z | `feat/f6-governance-identity` merged; pull request plan (run `48437797012`) and first governance run on `main` (run `48438160275`) without changes; environment `governance` created |
| 2026-12-10T00:22:21Z | `Policy Manager` removed from the CI identity (C3) |
| 2026-12-10, before 01:30Z | `test/f6-t5-retest` merged |
| 2026-12-10T01:30:06Z → 01:31:12Z | Retest T5 passed (T5b: run `48448957830`); F6 lowered to High |
| 2026-12-10T02:00:29Z | Previous copy of the governance state deleted from `tfstate` |
| 2026-12-10, evening | First apply of the security alerts: 9 rules of 10, the identity rule refused (`UnsupportedCondition`) |
| 2026-12-10T19:30:25Z | Second apply: the tenth rule (`mi-changes`) created; 19:30:27 ten rules verified |
| 2026-12-10T20:05:41Z → 20:15:35Z | Detection test T6 passed, 10/10, time to detect 2 min 40 s to 8 min 53 s |
| 2026-12-14T00:28:47Z → 00:35:55Z | S1-B replayed end to end by the CI identity (run `49185226063`): both alerts fired, 6 min 09 s and 5 min 49 s; milestone M4 reached |