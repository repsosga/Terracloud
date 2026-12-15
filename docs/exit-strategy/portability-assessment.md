# TerraCloud portability assessment

- Status: draft (L9, DORA pillar 4 — exit strategy input)
- Date: 2026-12-15
- Input: `docs/exit-strategy/dependency-map.md` (same row numbers)
- Out of scope, deliberately: no deployment on a second cloud provider. The equivalents below are named, not tested; the timed rebuild (M5) proves reproducibility, not portability to another provider.

## 1. How to read this assessment

For each service: the **standard equivalent** it could move to, the **export format** of its data or configuration, and the **migration effort**.

| Effort | Meaning (order of magnitude for a one-person team, not measured) |
|---|---|
| S | Mechanical: a command or a configuration change, hours |
| M | Rewrite: the configuration or the IaC is rewritten for the target, days |
| L | Redesign: the control works differently on the target and must be redesigned, weeks |

## 2. Assessment

| # | Service | Standard equivalent | Export format | Effort |
|---|---|---|---|---|
| 1 | Terraform state backend | Any Terraform backend: S3-compatible object storage, Google Cloud Storage, HCP Terraform, PostgreSQL | State JSON (`terraform state pull`); previous versions kept by blob versioning | S — `terraform init -migrate-state` |
| 2 | CI identities | OIDC workload identity federation: AWS IAM OIDC provider and role trust policy, Google Cloud Workload Identity Federation | Federated credentials and custom roles are declared in `bootstrap/create-ci-identities.py` and `bootstrap/terraform-*.json` | M — the GitHub OIDC trust is standard; the RBAC roles and the ABAC condition are Azure-specific and are rewritten in the target permission model |
| 3 | GitHub repository and Actions | GitLab CI/CD, Azure DevOps Pipelines, self-hosted Git forge | Git history: `git clone --mirror`; workflows: YAML specific to GitHub Actions; settings: `bootstrap/create-github-config.py` | M — the code moves as is; the workflows are rewritten; the OIDC issuer changes, so every federated credential changes |
| 4 | Third-party GitHub Actions | The tools they wrap (Trivy, Checkov, Terraform) run in any CI | Not applicable | S to M — follows row 3 |
| 5 | Terraform CLI and `azurerm` provider | OpenTofu (drop-in fork under the MPL 2.0 licence); local provider mirror (`terraform providers mirror`) to remove the registry dependency | Not applicable | S for the engine; L to change cloud provider, because the `azurerm` code describes Azure resources only |
| 6 | Docker Hub (base image) | Any OCI registry (a copy in our own registry, GitHub Container Registry, Quay) | OCI image | S — mirror the image and reference it by digest |
| 7 | PyPI | A package mirror (devpi, Artifactory) or a local wheelhouse (`pip download`) | Python wheels | S |
| 8 | App Service (container) | Any container runtime: Azure Container Apps, AWS App Runner or ECS Fargate, Google Cloud Run, Kubernetes | OCI image (row 10); application settings: names in `environments/dev` | M — the workload is unchanged; the hosting, its identity, its network integration and its secret references are rewritten |
| 9 | Web app managed identity | AWS IAM role for the service, Google Cloud service account | Nothing to export: an identity is recreated, not moved | M — rewritten together with row 8 |
| 10 | Container registry | Any OCI registry | OCI image: `docker pull` and `docker push`, or `oras copy` | S |
| 11 | Key Vault | HashiCorp Vault or OpenBao, AWS Secrets Manager, Google Secret Manager | Secret values read through the API (`az keyvault secret show`). The Key Vault backup format is **not** an exit format: it is an encrypted blob that can only be restored into a key vault of the same subscription and the same Azure geography | S for the secrets; the web app's secret references follow row 8 |
| 12 | Network | AWS VPC, security groups, PrivateLink, Route 53 private zones; Google Cloud VPC, firewall rules, Private Service Connect | Declared in `environments/dev` (Terraform, rewritten) | M — the concepts are universal, the resources are not |
| 13 | Log Analytics workspace | OpenSearch, Elastic, Grafana Loki, any SIEM | Query API, JSON or CSV (limits per query: 500,000 rows, 64 MB, 10 minutes, enough for this workspace); continuous export rules (JSON, new data only, billed); export jobs (Parquet, preview, billed) | M — the data is exportable; the KQL queries and the workbooks are rewritten |
| 14 | Application Insights, availability test, metric alert | Any OpenTelemetry (OTLP) backend; any synthetic monitoring tool | Telemetry: same as row 13 | S to M — the application is instrumented with OpenTelemetry (L6), so only the exporter changes in the code; the availability test and the alert are rewritten |
| 15 | Azure Policy | Policy as code on Terraform plans (Open Policy Agent, Conftest) before deployment; AWS Service Control Policies and AWS Config rules; Google Cloud Organization Policy | Policy definitions in JSON, versioned in `governance/policies`: they document the intent, not an executable rule elsewhere | L — Azure Policy denies at the Azure Resource Manager layer; the equivalents act at another layer or with other semantics |
| 16 | Security detection (Activity Log alerts, guard set) | AWS CloudTrail with EventBridge rules; Google Cloud Audit Logs with log-based alerts; SIEM rules (Sigma as a portable rule format) | The ten rules and their tests are specified in ADR-0013 and in the purple team report | L — the events, their names and their delivery delays differ on each provider; the detection test (T6) must be replayed |

## 3. What this shows

- **The data is portable.** Every data store exports to an open format: state JSON, OCI images, secret values, logs in JSON or CSV. None of them requires an Azure-specific tool to be read once exported.
- **The lock-in sits in the controls, not in the data.** The services rated L are the preventive and detective controls (Azure Policy, Activity Log alerts), and the M ratings are mostly the permission and hosting model around an unchanged workload. Leaving Azure would mean redesigning controls, not moving data.
- **Infrastructure as code makes the platform reproducible, not portable.** The Terraform code is the specification of what to rebuild elsewhere, not code that runs elsewhere.
- **One trap: the Key Vault backup.** It looks like an export but only restores into Azure, in the same subscription and geography. The secret export of L9 MUST 3 must read the values, which means protecting a plaintext export.

## 4. Inputs for the next L9 steps

- **MUST 3 (real export)**: the state of each Terraform root (`terraform state pull`: bootstrap, dev, governance), the application image, `app-demo-secret` (through the vault's private endpoint only), Log Analytics data (query API).
- **Exit strategy (MUST 5)**: the effort column gives the order of the steps; the L rows set the duration.