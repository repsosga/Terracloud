# M5 — timed rebuild report

- Status: accepted (L9 MUST 4, milestone M5)
- Date of the test: 2026-12-17, 00:19 to 01:22 UTC
- Procedure: `scripts/m5/m5-rebuild.sh` — evidence: `evidence/m5-20261217T001921Z` (outside the repository, sealed), detection: `evidence/detection-delays-20261217T013803Z`

## 1. Scenario and decisions

| Decision | Choice | Reason |
|---|---|---|
| Disaster simulated | Loss of the dev resource group and everything in it | The workload layer; the foundation (state backend, CI identities, GitHub configuration, guard set) is proven by its check scripts, not destroyed. The roadmap asks for a complete rebuild: this is a deliberate, documented reduction |
| How the disaster is caused | `az group delete`, after lifting the vault lock | An accidental or malicious deletion: resources vanish without Terraform knowing; the state stays stale |
| Who rebuilds first | The administrator applies `environments/dev`, then the CI regains control | The CI cannot create the web app identity nor the registry, and its main role needs the new identity's principal ID (ABAC); no permanent widening of the CI |
| Key Vault | Soft-deleted vault purged, secret restored from the encrypted export | Proves the export, not only the recovery; simulates a disaster found after the 7-day retention |
| Image | Restored from the export into the new, empty registry | Same digests as before the disaster |
| Clocks | Service RTO and posture RTO | A service back without its controls is an exposed service |

## 2. Results

| Measure | Value |
|---|---|
| Disaster declared (deletion returned) | 00:23:26 |
| **Service RTO** (to the first `GET /health` = 200) | **32 min 43 s** |
| **Posture RTO** (all controls back, the CI regained control, empty plan) | **58 min 59 s** |
| Exposure window (service back, controls not all back) | 26 min 16 s |

| Data | Recovery point |
|---|---|
| Application images | No loss: digests identical to the export |
| `app-demo-secret` | No loss: same value as the export of 2026-12-15 22:36, unchanged since |
| Terraform states | Not affected: the backend was not part of the scenario |
| Log Analytics and Application Insights history | **Lost** since the export (2026-12-15 22:35): about 26 hours of logs. The export holds the 30 days before it |

Both RTOs include the three incidents of section 4: they are what a real recovery would have met. No "RTO without incidents" is given: it would not be a measured figure.

## 3. Timeline (UTC)

| Time | Step |
|---|---|
| 00:20:19 | Vault lock lifted, deletion started |
| 00:23:26 | Deletion returned — **clock started** |
| 00:28:43 | Soft-deleted vault purged |
| 00:38:41 | Administrator apply of `environments/dev` stopped: orphaned diagnostic setting (incident 1) |
| 00:48:30 | `environments/dev` applied after importing it |
| 00:48:55 | Image restore stopped: skopeo cannot read the exported layout (incident 2); images pushed by hand through the registry API |
| 00:56:04 | `app-demo-secret` restored from the export (break-glass access, closed and verified) |
| 00:56:09 | **Service back** |
| 00:57:22 | `bootstrap/` applied by the administrator |
| 01:00:16 | Governance re-applied by its CI: `deny-webapp-mi-attach` back |
| 01:01:12 | CI identities restored, ABAC condition on the new principal |
| 01:01:29 | Vault lock step stopped without explanation (incident 3); succeeded when run again |
| 01:18:23 | Three check scripts compliant |
| 01:21:08 | CI dev workflow run succeeded: the CI regained control |
| 01:22:25 | Local plan of `environments/dev` empty — **posture back** |

## 4. Findings

1. **Orphaned diagnostic setting.** Diagnostic settings survive the deletion of their resource and reattach to a resource recreated with the same name (documented Azure behaviour). Terraform refused to create `diag-lp-tc-d-gwc-kv-001`, which already existed. Fixed in the procedure: such a diagnostic setting is now imported automatically, then the new plan is shown before applying again.
2. **The image export was complete but not restorable with the tool that wrote it.** Skopeo kept the Docker v2 manifests byte for byte in an OCI layout, then refused to read them back. Fixed: `scripts/m5/push-oci-layout.py` pushes the layout through the registry HTTP API, with the digests checked. The export procedure's completeness check proved every blob was present, not that a tool could restore them: only a restore proves restorability.
3. **Unexplained failure of the vault lock step.** The orchestrator discarded the output of `guard-alerts.sh`, so the cause was lost; the step succeeded when run again. Not explained, not reproduced. Fixed: the output of every sub-script is now kept in the evidence.
4. **The deletion was still running when the rebuild started.** Every deletion event between 00:20 and 00:33 carries the correlation ID of the `az group delete` operation, including a second pass of the same deletions between 00:30:28 and 00:32:57, after the CLI had returned and after Terraform had recreated the resource group (00:32:33). The two network security groups deleted at 00:32:54 and 00:32:57 were recreated at 00:33:03 and 00:33:04; no rebuilt resource was lost (the plan after the import contained no creation). The cause of the second pass is not established. Fixed: the procedure waits until the Activity Log shows no deletion for 10 minutes before rebuilding.
5. **The disaster itself is covered by no alert rule.** The deletion of the resource group, the vault, the registry, the workspace and the alert rules matched no rule. It was noticed only through side effects: lock deletion (alert after 4 min 37 s), role assignment deletions, identity deletion. All 42 events that matched a rule were detected, in 2 min 58 s to 8 min 56 s. Added to the backlog.
6. **The legitimate rebuild raised dozens of alerts.** During a real incident, this noise would hide useful signals. Not handled; noted as a limit.

## 5. Evidence

| Evidence (outside the repository) | Content |
|---|---|
| `evidence/m5-20261217T001921Z` | Timeline, clock marks, `rto.json`, manual image restore (`step4-manual.txt`), vault network configuration before and after the secret restore |
| `evidence/detection-delays-20261217T013803Z` | Detection of the disaster and of the rebuild: 42 of 42 matching events, uncovered operations |
| `evidence/ci-identities-20261217T010021Z`, `evidence/github-config-20261217T011818Z` and the state backend check of the same run | The three check scripts compliant after the rebuild |
| CI run `49949415479` | The CI dev workflow after the rebuild: succeeded |