# TerraCloud dependency map

- Status: accepted (L9, DORA pillar 4 — ICT third-party risk)
- Date: 2026-12-14
- Scope: every service the platform needs to **run** and to be **rebuilt from the repository** (Azure, Microsoft Entra ID, GitHub, Terraform and the software supply chain). Decision of 2026-12-14: the map covers the whole rebuild chain, not Azure alone.

## 1. How to read this map

**Criticality** is rated against Lumina Pay's critical function, the cross-border payment platform, on three axes:

| Axis | Question |
|---|---|
| Availability | What stops if the service is unreachable? |
| Integrity | What can someone do by modifying it? |
| Confidentiality | What does someone learn by reading it? |

Each axis gets one level: **Critical** (the payment service stops, or an attacker gains control of production or of protected data), **Important** (the service keeps running, but it can no longer be changed, rebuilt or monitored), **Minor** (comfort or visibility only). The overall criticality is the highest of the three.

**Lock-in** rates the effort to leave the service:

| Level | Meaning |
|---|---|
| Low | Standard format or protocol; an equivalent exists elsewhere; migration is mechanical |
| Medium | Standard concepts, proprietary configuration or API; migration means rewriting the configuration |
| High | No direct equivalent; migration means redesigning the control |

**Rebuilt by** names the versioned file that recreates the service. Every entry was checked against the live environment on 2026-12-14 (section 4).

## 2. The map

| # | Service | Role | Rebuilt by | Availability | Integrity | Confidentiality | Overall | Lock-in |
|---|---|---|---|---|---|---|---|---|
| 1 | Terraform state backend (Storage account `lptcstategwc001<sfx>`, ZRS, versioning, soft delete) | Source of truth of every Terraform root | `bootstrap/create-state-backend.sh` | Important | Critical | Critical | **Critical** | Low |
| 2 | CI identities (3 Entra ID applications, 5 federated credentials, 5 custom roles, ABAC condition) | Authenticate GitHub Actions to Azure, without secret | `bootstrap/create-ci-identities.py` + `bootstrap/*.tf` (5 role assignments) | Important | Critical | Minor | **Critical** | Medium |
| 3 | GitHub repository and Actions (environments, variables, secrets, OIDC issuer) | Source code, CI/CD, token issuer | `bootstrap/create-github-config.py` | Important | Critical | Minor | **Critical** | Medium |
| 4 | Third-party GitHub Actions (6 actions, referenced by tag) | Build, scan and deployment steps | Workflow files | Important | Critical | Minor | **Critical** | Medium |
| 5 | Terraform CLI and `azurerm` provider (HashiCorp registry) | Infrastructure as code engine | Downloaded at each `terraform init` | Important | Critical | Minor | **Critical** | Medium |
| 6 | Docker Hub (`python:3.12-slim` base image) | Base of the application image | `app/Dockerfile` | Important | Critical | Minor | **Critical** | Low |
| 7 | PyPI (`app/requirements.txt`) | Application dependencies | `app/requirements.txt` | Important | Critical | Minor | **Critical** | Low |
| 8 | App Service (plan and Linux web app, container) | Runs the payment platform | `environments/dev` (ephemeral layer) | Critical | Critical | Critical | **Critical** | Low (workload) / Medium (platform settings) |
| 9 | User-assigned managed identity `id-lp-tc-d-gwc-001` | Web app access to the registry and the vault | `environments/dev` ⚠️ | Critical | Critical | Minor | **Critical** | High |
| 10 | Container registry `lptcdgwc001<sfx>` (Basic) | Stores the application image | `environments/dev` ⚠️ | Important | Critical | Minor | **Critical** | Low |
| 11 | Key Vault (private endpoint only), secret `app-demo-secret` | Application secret, read by the web app identity at startup | Vault: `environments/dev`; secret value and vault lock: nothing ⚠️ | Important | Critical | Critical | **Critical** | Medium |
| 12 | Network (VNet, subnets, NSGs, private endpoint, private DNS zone) | Isolation, private access to the vault | `environments/dev` | Important | Important | Minor | **Important** | Medium |
| 13 | Log Analytics workspace (30 days) | Logs, detection, incident evidence | `environments/dev` | Important | Important | Important | **Important** | Medium |
| 14 | Application Insights, availability test, metric alert | SLO measurement, availability alerting | `environments/dev` (test and alert: ephemeral layer) | Important | Minor | Important | **Important** | Medium |
| 15 | Azure Policy (5 definitions, 10 assignments) | Preventive controls (deny, audit) | `governance/policies` | Minor | Critical | Minor | **Critical** | High |
| 16 | Security detection (12 Activity Log alerts, guard set, 2 action groups) | Detection of control-plane changes | `bootstrap/security-alerts.tf`, `bootstrap/guard-alerts.sh`, `environments/dev` | Important | Critical | Minor | **Critical** | High |
| 17 | Resources created by Azure itself (Network Watcher, Smart Detection action group, private endpoint NIC) | Platform side effects | Azure | Minor | Minor | Minor | **Minor** | — |

⚠️ Rows 9 and 10: the CI cannot recreate this resource, its roles grant `read` only (`Microsoft.ManagedIdentity/userAssignedIdentities/write` and `Microsoft.ContainerRegistry/registries/write` are missing). Row 11: no versioned file holds the secret value (exported, see section 4) nor the vault's own `CanNotDelete` lock, restored by hand on 2026-12-08 after the F7 incident. See section 5.

### Justifications that are not obvious

- **Confidentiality of the CI identities and of GitHub is Minor.** The five GitHub secrets hold identifiers (client, tenant and subscription IDs) and an e-mail address, none of which is a credential: without an OIDC token issued by GitHub for this repository, a client ID grants nothing. The repository itself becomes public at L10.
- **Integrity dominates.** Anything that can execute code in production or change privileges is Critical on integrity: pushing to `main` yields the CI identity, which can write the state and push an image that the web app runs. GitHub, the base image, the dependencies and the Terraform provider are part of the platform's control plane.
- **The state is not on the request path**, which is why its availability is only Important; it holds `sensitive` values in clear text and drives the next `apply`, which is why its integrity and confidentiality are Critical.
- **Azure Policy availability is Minor**: if the policy service stops, the payment service keeps running; deleting or weakening a policy, however, removes a preventive control.
- **Lock-in of Terraform is Medium, not Low**: the HCL language and the state format are portable (OpenTofu is a drop-in fork under an open-source licence), but the `azurerm` code describes Azure resources only. Infrastructure as code makes the platform reproducible, not cloud-agnostic.
- **Registry and vault availability is Important, not Critical**: a running instance keeps its image and its resolved secret; an outage only breaks the next start (restart, scale-out, platform maintenance). To be confirmed during M5.
- **Log Analytics confidentiality is Important**, measured on 2026-12-14 over 30 days: the application requests are `GET /health` and 404s only, client IP addresses are masked (`0.0.0.0`), but the Key Vault audit log records the identity and the IP address of every caller, administrators included (personal data under the GDPR).
- **The web app reads its secret at startup**: every `SecretGet` of `app-demo-secret` over 30 days comes from the web app identity, at dates matching deployments of the ephemeral layer.
- **The application workload has Low lock-in**: it is a standard container image, runnable on any container runtime; the App Service settings around it (identity, network integration, configuration) are what would be rewritten. The application is instrumented with OpenTelemetry (L6), which keeps telemetry portable; the availability test and the alert rules are not.

## 3. Rebuild order

Each layer needs the previous one.

1. State backend — `bootstrap/create-state-backend.sh --create`
2. CI identities — `bootstrap/create-ci-identities.py --create` (re-run after each step: items whose scope does not exist yet are reported as PENDING)
3. GitHub configuration — `bootstrap/create-github-config.py --create` (`--sync-values` if the identities were recreated)
4. `bootstrap/` Terraform root, applied by the administrator (role assignments, security alerts)
5. Guard set and locks — `bootstrap/guard-alerts.sh` (needs the state resource group)
6. Governance — `governance/policies`, through the governance workflow
7. Dev persistent layer — `environments/dev`, through the CI
8. Dev ephemeral layer — same root; destroyed by `terraform-destroy-dev` (target: the service plan; the web app, availability test and metric alert follow through dependencies)

## 4. Evidence

| Check | Evidence folder (outside the repository) | Result |
|---|---|---|
| Read-only inventory (31 resources, 15 types) | `evidence/l9-inventory-20261214T011219Z` | — |
| State backend vs `create-state-backend.sh` | `evidence/state-backend-20261214T023708Z` | No drift |
| CI identities vs `create-ci-identities.py` | `evidence/ci-identities-20261214T212052Z` | 0 missing, 0 drift |
| GitHub configuration vs `create-github-config.py` | `evidence/github-config-20261214T220228Z` | 0 missing, 0 drift (orphan environment `AZURE` known) |
| Log Analytics content over 30 days (tables, request routes, client IP masking, Key Vault reads) | KQL queries run on 2026-12-14, not sealed | See section 2 justifications |
| Real export of images, states, logs and secrets (L9 MUST 3) | `evidence/l9-export-20261215T223436Z` | Completed and verified, see `data-export.md` |

The creation mode of the three scripts has not run against Azure or GitHub yet: its first real run is the timed rebuild test (M5).

## 5. Known gaps for the rebuild test (M5)

- **The CI cannot create the web app identity nor the container registry** (rows 9 and 10). How they are recreated during M5 is an open decision.
- **The ABAC condition needs the principal ID of the web app identity**: the Dev Resource Manager assignment can only be created once that identity exists.
- **Full destruction is an administrator action**: the CI no longer holds `resourceGroups/delete`, and `terraform-destroy-dev` targets the service plan only. The `CanNotDelete` locks on the state and guard resource groups must be lifted deliberately.
- **The `Plan reviewer` environment only allows protected branches**, while branch protection is not available on the current GitHub plan: its behaviour during M5 is to be observed. *Update 2026-12-19: the repository is public and `main` is protected by the `Protect Main` ruleset; `Plan reviewer` allows protected branches only and requires a reviewer, the single maintainer, with self-review allowed ([history scan report, §6](../security/history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19)).*
- **The vault content is not reproducible**: `app-demo-secret` was not created by Terraform, and nothing in the repository holds a way to recreate its value. Its export and restoration are the subject of L9 MUST 3.
- **Key Vault soft delete** (measured 2026-12-15): retention 7 days, purge protection disabled. A deleted vault keeps its name for 7 days: recreating it with the same name needs a recovery or a purge.
- **The vault's own lock is not rebuilt by anything**, and it blocks the revocation of any role assigned on the vault: temporary roles must be assigned above it.
- **A recreated GitHub repository gets a new repository ID**: every federated credential subject changes (immutable subject format). `create-github-config.py` detects it and names the fix.

## 6. Points to confirm during M5

- Registry and vault availability (rows 10 and 11): rated on the assumption that only the next start of the web app is affected.

## 7. Concentration

Azure, Microsoft Entra ID and GitHub belong to the same provider group (Microsoft). The hosting, the identity provider and the control plane (code, CI, token issuer) therefore share one provider. This is analysed in the concentration risk assessment (L9 SHOULD).