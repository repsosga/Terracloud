# Scripts index

Terraform describes the desired state of the platform, and the pipelines apply it.
The scripts do something else. Some are read-only checks: drift against the expected configuration, inventory, detection delays, history scan. Others are exceptional procedures that Terraform cannot or must not run: bootstrap of the foundation, break-glass access, timed rebuild, security tests.
Unless stated otherwise, run them from the repository root, signed in with `az` (and `gh` where needed), and read the header of a script before running it.

**Kind**: `operational` is meant to be run again; `one-shot evidence` served once for a test and is kept as evidence; `helper` is called by another script or by a workflow. **Changes Azure/GitHub?** is about Azure and GitHub only: most scripts also write local evidence files.

## bootstrap

| Script | Purpose | Kind | Changes Azure/GitHub? | Related document |
|---|---|---|---|---|
| [`create-state-backend.sh`](../bootstrap/create-state-backend.sh) | Checks, or (re)creates, the Terraform state backend, the first layer of any rebuild. | operational | read-only; writes with `--create` | [Dependency map, §3](../docs/exit-strategy/dependency-map.md#3-rebuild-order) |
| [`create-ci-identities.py`](../bootstrap/create-ci-identities.py) | Checks, or (re)creates, the three GitHub Actions identities, their federated credentials, the five custom roles and the role assignments that no Terraform root declares. | operational | read-only; writes with `--create` | [Dependency map, §3](../docs/exit-strategy/dependency-map.md#3-rebuild-order) |
| [`create-github-config.py`](../bootstrap/create-github-config.py) | Checks, or (re)creates, the GitHub configuration the workflows need: environments, variables, secrets, Actions settings, OIDC subject template. | operational | read-only; writes with `--create` or `--sync-values` | [Dependency map, §3](../docs/exit-strategy/dependency-map.md#3-rebuild-order) |
| [`guard-alerts.sh`](../bootstrap/guard-alerts.sh) | Creates the guard set watching the dev alerting configuration, and the deletion locks protecting the Terraform state, the guard set and the dev Key Vault. | operational | writes | [ADR 0013](../docs/adr/0013-alert-on-security-relevant-operations-with-activity-log-alerts.md) |

## scripts (root)

| Script | Purpose | Kind | Changes Azure/GitHub? | Related document |
|---|---|---|---|---|
| [`kv-admin-session.sh`](kv-admin-session.sh) | Opens a temporary, IP-restricted administrator session on the private Key Vault, with a just-in-time role, closed again whatever happens. | operational | writes (closed at exit) | [ADR 0009](../docs/adr/0009-use-a-temporary-ip-restricted-opening-for-administrator-access-to-the-private-key-vault.md) |
| [`security-alerts.sh`](security-alerts.sh) | Applies the security alert rules of `bootstrap/security-alerts.tf` from an up-to-date `main`, with a checked plan, then verifies them in Azure and seals the evidence; `--plan-only` stops after the plan. | operational | writes (`terraform apply` of `bootstrap/`) | [ADR 0013](../docs/adr/0013-alert-on-security-relevant-operations-with-activity-log-alerts.md) |
| [`smoke-test.sh`](smoke-test.sh) | Checks that the Web App answers on `/health` after a deployment. | operational | read-only | [SLO](../docs/slo.md) |
| [`t6-detection-test.sh`](t6-detection-test.sh) | Detection test T6 of the security alerts: one benign action per rule, with a measured time to detect. | one-shot evidence | writes (throwaway objects) | [Purple team report, §12.6](../docs/security/purple-team-report.md#126-security-alerts-and-detection-test-t6-2026-12-10) |

## f6: remediation retests of finding F6

| Script | Purpose | Kind | Changes Azure/GitHub? | Related document |
|---|---|---|---|---|
| [`remove-ci-policy-manager.sh`](f6/remove-ci-policy-manager.sh) | Removes `TerraCloud Terraform Policy Manager` from the infrastructure CI once the dedicated governance identity runs the governance pipeline. | one-shot evidence | writes | [Purple team report, §12.5](../docs/security/purple-team-report.md#125-governance-identity-and-retest-t5-2026-12-09--2026-12-10) |
| [`t1-audit-restest.sh`](f6/t1-audit-restest.sh) | F6 remediation retest T1 (Audit mode). | one-shot evidence | writes (ephemeral compute, destroyed at the end) | [Purple team report, §12](../docs/security/purple-team-report.md#12-remediation-verification-and-post-exercise-incident) |
| [`t2-t4-deny-retest.sh`](f6/t2-t4-deny-retest.sh) | F6 remediation retests T2, T3 and T4 (Deny mode). | one-shot evidence | writes (ephemeral compute, destroyed at the end) | [Purple team report, §12](../docs/security/purple-team-report.md#12-remediation-verification-and-post-exercise-incident) |
| [`t5-retest.sh`](f6/t5-retest.sh) | Retest T5: the infrastructure CI identity can no longer disable the policy `deny-webapp-mi-attach`. | one-shot evidence | writes (dispatches `f6-t5-retest.yml`) | [Purple team report, §12.5](../docs/security/purple-team-report.md#125-governance-identity-and-retest-t5-2026-12-09--2026-12-10) |
| [`t5-ci-writes.sh`](f6/t5-ci-writes.sh) | Retest T5b, run on the GitHub runner as the infrastructure CI identity: no-op writes on the policy, expected to be refused. | helper | attempts writes (expected `403`) | [`f6-t5-retest.yml`](../.github/workflows/f6-t5-retest.yml) |
| [`t5a-rbac-review.py`](f6/t5a-rbac-review.py) | Retest T5a: static review of the Azure RBAC of the infrastructure CI identity. | helper | read-only | [`t5-retest.sh`](f6/t5-retest.sh) |

## l8: purple team exercise

| Script | Purpose | Kind | Changes Azure/GitHub? | Related document |
|---|---|---|---|---|
| [`create-twin.sh`](l8/create-twin.sh) | Creates the twin application and service principal with a 24-hour self-signed certificate, and saves their IDs outside the repository. | one-shot evidence | writes (application, service principal, certificate) | [L8 runbook](../docs/runbooks/l8-purple-team-execution.md) |
| [`replicate-roles.sh`](l8/replicate-roles.sh) | Copies every direct role assignment of the CI service principal to the twin's principal, same role and scope; conditions are not copied (finding F1). | one-shot evidence | writes (role assignments) | [L8 runbook](../docs/runbooks/l8-purple-team-execution.md) |
| [`prove-equivalence.sh`](l8/prove-equivalence.sh) | Compares the role assignments (role and scope) of the CI and twin principals; conditions are not compared (finding F1). | one-shot evidence | read-only | [L8 runbook](../docs/runbooks/l8-purple-team-execution.md) |
| [`kill-switch.sh`](l8/kill-switch.sh) | Kill switch: best effort, it attempts every action even if one fails. | one-shot evidence | writes | [L8 runbook](../docs/runbooks/l8-purple-team-execution.md) |
| [`verify-teardown.sh`](l8/verify-teardown.sh) | Post-teardown verification of the L8 exercise. | one-shot evidence | read-only | [L8 runbook, §8.9](../docs/runbooks/l8-purple-team-execution.md#89-verify) |
| [`cleanup-teardown.sh`](l8/cleanup-teardown.sh) | Finishes the twin teardown that `az ad app delete` left incomplete: orphaned role assignments, Entra recycle bin, local state copies. | one-shot evidence | writes with `APPLY=1` (dry-run by default) | [Purple team report, §6.4](../docs/security/purple-team-report.md#64-the-teardown-judged-clean-was-not-f9) |

## l9: dependencies, data export, detection

| Script | Purpose | Kind | Changes Azure/GitHub? | Related document |
|---|---|---|---|---|
| [`inventory.sh`](l9/inventory.sh) | Read-only inventory of the TerraCloud dependencies, input of the dependency map and of the portability assessment. | operational | read-only | [Dependency map, §4](../docs/exit-strategy/dependency-map.md#4-evidence) |
| [`export.sh`](l9/export.sh) | Real export of the data and secrets, each export proven complete. | operational | writes (temporary break-glass roles and vault opening, closed at the end) | [Data export](../docs/exit-strategy/data-export.md) |
| [`detection-delays.py`](l9/detection-delays.py) | Measures the detection delays of the Activity Log alerts over a time window. | operational | read-only | [Data export, §5](../docs/exit-strategy/data-export.md#5-detection-of-the-break-glass-accesses) |
| [`remove-vault-break-glass-role.sh`](l9/remove-vault-break-glass-role.sh) | One-off fix: removes the temporary `Key Vault Secrets User` role left on the vault by `export.sh`. | one-shot evidence | writes (vault lock lifted, then recreated) | [Data export, §4](../docs/exit-strategy/data-export.md#4-findings) |
| [`concentration-facts.sh`](l9/concentration-facts.sh) | Read-only facts for the concentration risk assessment: regions, zone and region redundancy, region references in the code, location policies, European regions visible with their pair. | operational | read-only | [Concentration risk, §2](../docs/exit-strategy/concentration-risk.md#2-measured-facts) |
| [`recovery-region-check.sh`](l9/recovery-region-check.sh) | Read-only check of the necessary conditions for a rebuild in the recovery region (France Central by default): zones, resource types and providers, App Service plan SKU, state backend SKU; it does not prove a deployment succeeds. | operational | read-only | [Concentration risk, §4.3](../docs/exit-strategy/concentration-risk.md#43-recovery-region) |

## m4: scenario S1-B replayed by the real CI identity

| Script | Purpose | Kind | Changes Azure/GitHub? | Related document |
|---|---|---|---|---|
| [`m4-replay.sh`](m4/m4-replay.sh) | Replays S1-B end to end with the real infrastructure CI identity, with a counter-proof and a measured time to detect. | one-shot evidence | writes (dispatches `m4-s1b-replay.yml`) | [Purple team report, §12.7](../docs/security/purple-team-report.md#127-end-to-end-replay-of-s1-b-with-the-real-ci-identity-2026-12-14-milestone-m4) |
| [`s1b-ci-actions.sh`](m4/s1b-ci-actions.sh) | Runner side of S1-B: a vault firewall rule added and removed at once, and the vault diagnostic setting rewritten with its own content. | helper | writes (no exposure) | [`m4-s1b-replay.yml`](../.github/workflows/m4-s1b-replay.yml) |

## m5: timed rebuild

| Script | Purpose | Kind | Changes Azure/GitHub? | Related document |
|---|---|---|---|---|
| [`m5-rebuild.sh`](m5/m5-rebuild.sh) | Timed rebuild of the workload after the loss of the dev resource group. It **starts by deleting that resource group** (the simulated disaster). | operational | writes | [M5 rebuild report](../docs/exit-strategy/m5-rebuild-report.md) |
| [`push-oci-layout.py`](m5/push-oci-layout.py) | Pushes every tagged image of the exported OCI layout to the registry through its HTTP API, byte for byte, and checks each manifest digest against the export. | helper | writes (blobs and manifests in the registry) | [M5 rebuild report, §4](../docs/exit-strategy/m5-rebuild-report.md#4-findings) |

## l10: publication checks

| Script | Purpose | Kind | Changes Azure/GitHub? | Related document |
|---|---|---|---|---|
| [`history-scan.sh`](l10/history-scan.sh) | Read-only scan of every ref GitHub holds (branches, tags, pull-request refs) for secrets, identifiers and personal data; masked output only. | operational | read-only | [History scan report](../docs/security/history-scan-report.md) |
| [`scan-worktree.sh`](l10/scan-worktree.sh) | Read-only scan of the working tree for subscription, tenant and directory-object IDs and public IPv4 addresses; exit code 3 when one is found. | operational | read-only | [History scan report, §5](../docs/security/history-scan-report.md#5-decision-2026-12-18) |
| [`mask.py`](l10/mask.py) | Masking helpers shared by the history scan. | helper | read-only | — |
| [`extract.py`](l10/extract.py) | Parses the full history (patches, merge diffs, messages, metadata) of the temporary mirror. | helper | read-only | — |
| [`classify.py`](l10/classify.py) | Classifies every GUID on its full value with read-only `az` commands. | helper | read-only | — |
| [`render.py`](l10/render.py) | Turns the extraction and classification results into masked evidence files. | helper | read-only | — |
| [`sensfiles.py`](l10/sensfiles.py) | Lists every sensitive-pattern path that existed in any commit, and audits every version of `environments/dev/image.auto.tfvars`. | helper | read-only | — |
