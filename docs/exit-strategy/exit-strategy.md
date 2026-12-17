# TerraCloud exit strategy

- Status: accepted (L9 MUST 5)
- Date: 2026-12-17
- Owner: platform engineer (preparation and execution); decision: Lumina Pay management body
- Review: yearly, and after any change of the dependency map, of the export procedure or of the rebuild procedure
- Inputs: [dependency map](dependency-map.md), [portability assessment](portability-assessment.md), [data export](data-export.md), [M5 rebuild report](m5-rebuild-report.md)

## 1. Purpose and scope

Article 28(8) of DORA requires exit strategies for ICT services supporting critical or important functions. They must cover the failure of the provider as well as the end of the contract, allow an exit without disrupting the business, without weakening regulatory compliance and without harming the services provided to clients, and they must be documented, tested and reviewed periodically.

The critical function is Lumina Pay's cross-border payment platform. The services in scope are the seventeen services of the dependency map; the provider in scope is Microsoft (Azure, Microsoft Entra ID, GitHub), which carries the hosting, the identities and the control plane of the platform.

This strategy has two plans, because the two situations have nothing in common but the destination:

| | Planned exit (section 3) | Stressed exit (section 4) |
|---|---|---|
| Situation | The contract ends, or the provider must be replaced | The provider fails or the access to it is lost |
| Time available | Weeks to months | None |
| Source of the rebuild | The live platform, a fresh export, the repository | The last offline export and an offline copy of the repository |
| Duration | Estimated | Partly measured (M5, in Azure) |

## 2. Triggers

| Trigger | Plan | Who decides |
|---|---|---|
| Contract termination or non-renewal, by either party | Planned | Management body |
| Request of the competent authority | Planned | Management body |
| The provider no longer meets a requirement (data residency, certification, legal or sanctions constraint) | Planned, or stressed if immediate | Management body |
| Material, lasting deterioration of the service quality | Planned | Management body, on the platform engineer's report |
| Concentration risk judged unacceptable | Planned | Management body |
| Loss of access to the subscription or to the tenant (suspension, compromise of the administrator account) | Stressed | Platform engineer declares; management body confirms |
| Provider unavailability lasting beyond the tolerance of the payment service, with no recovery date | Stressed | Platform engineer declares; management body confirms |
| Insolvency or sudden termination of the provider | Stressed | Management body |

A loss of the workload inside Azure (resources deleted, the subscription still reachable) is not an exit: it is handled by the rebuild procedure (`scripts/m5/m5-rebuild.sh`, M5).

## 3. Planned exit

| Phase | Steps | Inputs |
|---|---|---|
| 0. Decide and notify | Decision of the management body; contractual notice; information of the competent authority as required for a change of a critical outsourcing | Triggers (section 2) |
| 1. Prepare the target | Choose the target provider (alternative architecture, L9 SHOULD); rewrite the infrastructure code for it; recreate the CI identities with OIDC federation to the target; rewrite the controls rated L (policies, detection) | Portability assessment: equivalents and efforts |
| 2. Build in parallel | Build the target from the repository; restore a fresh export (images, secret); replay the equivalent of the check scripts and of the detection test (T6) on the target | `scripts/l9/export.sh`, `scripts/m5/push-oci-layout.py`, data export restore steps |
| 3. Cut over | Freeze changes; final export; switch the traffic; check the service; measure the detection on the target | Final export |
| 4. Decommission | Export the logs still under retention obligations; destroy the Azure resources; delete the CI identities and the federated credentials; remove the GitHub configuration; check that nothing is left with the inventory script | `scripts/l9/inventory.sh`, `bootstrap/` scripts in check mode |

**Duration: estimated, not measured.** The longest phase is phase 1, driven by the services rated L in the portability assessment (Azure Policy and the security detection must be redesigned, not migrated) and by the rewrite of the infrastructure code. For a one-person team, the order of magnitude is several weeks of work, to which the contractual notice period adds. No figure is given beyond this order of magnitude: none was measured.

## 4. Stressed exit

The provider cannot be reached. Everything must come from outside Microsoft.

| Step | Action | Proven? |
|---|---|---|
| 1. Declare | The platform engineer declares the stressed exit; the management body confirms | — |
| 2. Retrieve the inputs | Offline copy of the export (USB drive), its passphrase (password manager), offline copy of the repository | Export copy verified by the M5 barrier on 2026-12-17 (`sha256sum -c`, archive decrypted); **no offline copy of the repository** (accepted, section 6) |
| 3. Stand up a minimal target | A container runtime, a container registry and a secret store at the target provider | Not tested |
| 4. Restore | Push the images (`push-oci-layout.py`, any registry implementing the registry HTTP API; its authentication is written for Azure Container Registry and must be adapted); write the secret; start the container | Proven in Azure during M5: same digests, same secret |
| 5. Service back, degraded | The payment service runs without the Azure controls (policies, alerts, private network) | Not tested outside Azure |
| 6. Rebuild the controls | As in the planned exit, phases 1 and 2 | — |

**Duration: partly measured.** In Azure, with the infrastructure code ready, the service came back in 32 min 43 s and the full security posture in 58 min 59 s (M5, 2026-12-17). At another provider, the infrastructure code does not exist yet: the service could only come back in the degraded mode of step 5, and that duration has not been measured. The planned portability proof of concept (L9 COULD: the application container on a standard runtime) would measure it.

**Data loss (recovery point).** Images and the secret: none since the export. Logs: everything after the last export; the export is manual, the last one dates from 2026-12-15.

## 5. Testing and review

| What | Status | Evidence |
|---|---|---|
| Export of all the data, verified complete | Tested on 2026-12-15 | `evidence/l9-export-20261215T223436Z` |
| Restore of the export into a rebuilt platform | Tested in Azure on 2026-12-17 | M5 report |
| Detection of the break-glass accesses used by the export | Tested on 2026-12-15: 17 of 17 detected | Data export, section 5 |
| Rebuild of the workload in Azure, timed | Tested on 2026-12-17 | M5 report |
| Restore outside Azure | **Not tested** | — |
| Planned exit to another provider | **Not tested** (out of scope by design) | — |

This strategy is reviewed yearly and after any change of its inputs. The export and the M5 rebuild are replayed at each review; the export's age is the recovery point of the logs.

## 6. Limits

- **No second provider was deployed.** It is out of scope by design (budget, no second account); the timed rebuild proves the reproducibility of the platform, not its portability to another provider.
- **M5 covered the workload only.** The foundation (state backend, CI identities, GitHub configuration, guard set) is proven by its check scripts, not by a destruction.
- **The stressed exit depends on Microsoft for its own inputs.** The repository is on GitHub (Microsoft) and no offline copy of it exists: if GitHub is lost, the infrastructure code is lost with it, and only the data can be restored. Accepted on 2026-12-18; not planned.
- **One offline copy of the export, on a USB drive,** and its passphrase in a password manager: both are single points of failure. Action: a second copy outside Microsoft and outside the workstation.
- **The export is manual.** The recovery point of the logs is the date of the last export. Action: an export cadence.
- **The image restore script authenticates to Azure Container Registry only.** It must be adapted to the target registry's authentication.
- **A rebuild raises dozens of alerts**, which would hide useful signals during a real incident (M5 report, finding 6).
- **The disaster itself matched no alert rule** (M5 report, finding 5): a deletion of resources is noticed only through its side effects.