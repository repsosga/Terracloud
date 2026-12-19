# TerraCloud

TerraCloud is the Azure platform of Lumina Pay, a fictional Luxembourg payment institution subject to DORA and, for its cloud outsourcing, to CSSF Circular 22/806.
It is built as a company project would be: infrastructure as code, pipelines without stored secrets, architecture decisions, a purple team exercise and a timed rebuild.
It runs one development environment in Germany West Central, on a budget of about €100.

## Key results

| Result | Evidence |
|---|---|
| Timed rebuild after the loss of the dev resource group: service back in **32 min 43 s**, full security posture in **58 min 59 s** | [M5 rebuild report, §2](docs/exit-strategy/m5-rebuild-report.md#2-results) |
| During that rebuild, **42 of 42** events that matched an alert rule were detected, in 2 min 58 s to 8 min 56 s | [M5 rebuild report, §4 finding 5](docs/exit-strategy/m5-rebuild-report.md#4-findings) |
| **17 of 17** break-glass actions of the data export were detected | [Data export, §5](docs/exit-strategy/data-export.md#5-detection-of-the-break-glass-accesses) |
| Detection test T6: **10 of 10** security alerts fired, in 2 min 40 s to 8 min 53 s | [Purple team report, §12.6](docs/security/purple-team-report.md#126-security-alerts-and-detection-test-t6-2026-12-10) |
| Purple team: **3 scenarios, 10 findings**; none is Critical after remediation | [Purple team report, §1](docs/security/purple-team-report.md#1-executive-summary) |
| **No secret** found by gitleaks in 225 commits and 89 pull-request refs (scan of 2026-12-17) | [History scan report, §2](docs/security/history-scan-report.md#2-secrets-gitleaks) |
| **14 architecture decision records**, all accepted | [ADR index](docs/README.md#architecture-decision-records) |

## Architecture

```mermaid
flowchart LR
  GHA["GitHub Actions"] -- "OIDC token, no stored secret" --> ENTRA["Microsoft Entra ID<br/>3 CI applications:<br/>apply, read-only plan, governance"]
  ENTRA -- "Azure RBAC" --> SUB
  subgraph SUB["Azure subscription, Germany West Central"]
    POL["Azure Policy<br/>5 definitions, 10 assignments"]
    subgraph STATE["rg-lp-tc-state-gwc-001: state"]
      SA[("Storage account, ZRS<br/>Terraform states")]
    end
    subgraph SEC["rg-lp-tc-d-gwc-sec-001: security"]
      SECAL["10 security Activity Log alerts"]
      GUARD["Guard set:<br/>action group + 2 alerts"]
    end
    subgraph DEV["rg-lp-tc-d-gwc-001: dev"]
      subgraph PERS["Persistent layer"]
        VNET["VNet: app integration<br/>and private endpoint subnets, NSGs"]
        PE["Private endpoint<br/>+ private DNS zone"]
        KV["Key Vault<br/>public access disabled"]
        MI["User-assigned<br/>managed identity"]
        ACR["Container registry"]
        LAW["Log Analytics workspace"]
        AI["Application Insights"]
        DEVAL["Action group + 2 alerts:<br/>vault and diagnostic changes"]
      end
      subgraph EPH["Ephemeral layer, destroyed between sessions"]
        PLAN["App Service plan P1v3"]
        APP["Linux Web App<br/>container"]
        AVAIL["Availability test<br/>+ metric alert"]
      end
    end
  end
  PLAN --- APP
  APP -- "VNet integration" --> VNET
  VNET --> PE -- "vault" --> KV
  APP -. "runs as" .-> MI
  MI -- "AcrPull" --> ACR
  MI -- "Key Vault Secrets User" --> KV
  MI -- "Monitoring Metrics Publisher" --> AI
  KV -- "AuditEvent" --> LAW
  AI --> LAW
  AVAIL -- "GET /health" --> APP
```

Each node is declared in [`environments/dev`](environments/dev), [`governance/policies`](governance/policies) or [`bootstrap/security-alerts.tf`](bootstrap/security-alerts.tf), except the CI applications, the state backend and the guard set. These are created by the [bootstrap scripts](scripts/README.md#bootstrap).

## How it is delivered

```mermaid
flowchart TD
  PR["Pull request to main"] --> VAL["PR validation<br/>Terraform: fmt, validate, Checkov (dev), plan as the read-only identity<br/>App: docker build, Trivy"]
  VAL --> REV["Review of the pull request<br/>(not enforced by GitHub)"]
  REV --> MERGE["Merge to main"]
  MERGE -- "app/** changed" --> BUILD["App - Build and Push<br/>Trivy, image tagged with the commit SHA"]
  MERGE -- "governance/policies/** changed" --> GOV["Terraform Governance - Apply<br/>governance identity"]
  MERGE -- "started by hand" --> DPLAN["Terraform Dev - Apply (gated): plan job<br/>read-only identity"]
  DPLAN --> DAPPLY["apply job, environment Plan reviewer<br/>new plan, destroy guard, apply as the apply identity"]
  BUILD -. "new tag written to environments/dev/image.auto.tfvars<br/>(ADR 0006)" .-> PR
```

The web app runs the image named in [`environments/dev/image.auto.tfvars`](environments/dev/image.auto.tfvars): a new version is deployed by a pull request that changes this one line, followed by the dev apply ([ADR 0006](docs/adr/0006-manage-the-deployed-image-version-through-a-versioned-tfvars-file.md)).

## Deploy and destroy

**(a) Foundation, built once on an empty subscription, by an administrator.** It follows the M5 sequence (`scripts/m5/m5-rebuild.sh`, step numbers in the comments). M5 kept the foundation and only checked it, so the lines marked *not run by M5* were never executed against Azure or GitHub.

```bash
bootstrap/create-state-backend.sh --create                    # not run by M5 (checked at step 11)
bootstrap/create-ci-identities.py --create                    # step 9; items whose scope is missing stay PENDING
ALERT_EMAIL=<guard address> bootstrap/create-github-config.py --create   # not run by M5 (checked at step 11)
terraform -chdir=environments/dev plan -input=false -out=m5.tfplan && terraform -chdir=environments/dev apply -input=false m5.tfplan   # step 3
ALERT_EMAIL=<guard address> bootstrap/guard-alerts.sh         # step 10 in M5; here before bootstrap/, see below
terraform -chdir=bootstrap plan -input=false -out=m5.tfplan && terraform -chdir=bootstrap apply -input=false m5.tfplan   # step 7; needs bootstrap/ci.auto.tfvars (not versioned)
gh workflow run terraform-governance-main.yml --ref main       # step 8
bootstrap/create-ci-identities.py --create                    # step 9: CI roles, ABAC on the web app principal
bootstrap/create-state-backend.sh && bootstrap/create-ci-identities.py && bootstrap/create-github-config.py   # step 11: checks, read-only
```

**(b) A working session**, through the pipelines:

```bash
gh workflow run terraform-dev-main.yml --ref main              # step 11: the CI applies the persistent and ephemeral layers
gh workflow run terraform-destroy-dev.yml --ref main -f confirm=destroy-dev   # end of session: ephemeral layer only
```

Why this order:
- `environments/dev` is applied by the administrator first. The CI cannot create the web app identity or the registry, and its main role needs the new identity's principal ID ([M5 report, §1](docs/exit-strategy/m5-rebuild-report.md#1-scenario-and-decisions)).
- `bootstrap/` reads the dev resource group, the web app identity, the security resource group and the guard action group through data sources, so `guard-alerts.sh` runs before it. M5 ran that script at step 10 only to put the vault lock back, because the guard set already existed.
- The web app runs the image named in `image.auto.tfvars`. M5 restored the images from the export at step 4.

The full, timed procedure is [`scripts/m5/m5-rebuild.sh`](scripts/m5/m5-rebuild.sh). It **starts by deleting the dev resource group**.

## Limits and out of scope

- **No second provider was deployed.** The rebuild proves that the platform can be reproduced, not that it can move to another provider. No offline copy of the repository exists ([exit strategy, §6](docs/exit-strategy/exit-strategy.md#6-limits)).
- **Development environment only**: there is no production environment ([purple team report, §2](docs/security/purple-team-report.md#2-context-and-objectives)).
- **One region, written into the code.** The recovery region, France Central, has been chosen but no deployment has proven it ([concentration risk, §4.3–4.4](docs/exit-strategy/concentration-risk.md#43-recovery-region)).
- **The App Service plan is not zone-redundant**: losing one zone can stop the payment service (finding Z1, [concentration risk, §3](docs/exit-strategy/concentration-risk.md#3-zone-loss)).
- **The timed rebuild covered the workload only.** The foundation was proven by its check scripts and was not destroyed ([M5 report, §1](docs/exit-strategy/m5-rebuild-report.md#1-scenario-and-decisions)).
- **Detection gaps:** the deletion of resources matched no alert rule, and nothing watches lock creation. A rebuild also raises dozens of alerts ([M5 report, §4](docs/exit-strategy/m5-rebuild-report.md#4-findings); [data export, §5](docs/exit-strategy/data-export.md#5-detection-of-the-break-glass-accesses)).
- **Human approval is a pause, not a four-eyes control.** The `Plan reviewer` environment requires a reviewer before the gated apply. The only reviewer is the single maintainer, and self-review is allowed: the approval is a deliberate, recorded pause. `main` is protected by a ruleset: pull request required (0 approvals), no force-push, no deletion. No status check is required, because the three PR workflows filter on paths ([backlog](docs/backlog.md#cicd); [history scan report, §6](docs/security/history-scan-report.md#6-pre-publication-checks-and-publication-2026-12-19)).
- **The register of information is incomplete**: contract data and legal identifiers are missing (the entity is fictional), no provider has been audited and no alternative provider has been assessed ([register of information, §10](docs/exit-strategy/register-of-information.md#10-gaps)).

## Repository map

| Folder | Content |
|---|---|
| [`.github/workflows/`](.github/workflows) | CI/CD: PR validation, gated dev apply, governance apply, image build, ephemeral destroy |
| [`app/`](app) | The containerised Python application and its Dockerfile |
| [`bootstrap/`](bootstrap) | Foundation: custom roles, CI identity and GitHub configuration scripts, security alerts |
| [`environments/dev/`](environments/dev) | The dev Terraform root: network, Key Vault, registry, monitoring, App Service |
| [`governance/policies/`](governance/policies) | Azure Policy definitions and assignments, applied by the governance identity |
| [`scripts/`](scripts) | Checks, exceptional procedures and test evidence: see the [scripts index](scripts/README.md) |
| [`docs/`](docs) | ADRs, runbooks, security and exit strategy documents: see the [documentation index](docs/README.md) |
