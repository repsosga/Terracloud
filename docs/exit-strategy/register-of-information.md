# TerraCloud register of information (DORA Article 28(3))

- Status: proposed (L9 SHOULD, DORA pillar 4 — ICT third-party risk)
- Date: 2026-12-18
- Owner: platform engineer (ICT content); contract data: procurement; approval: Lumina Pay management body
- Review: at every new, changed or ended ICT arrangement, and before each yearly submission
- Inputs: [dependency map](dependency-map.md), [portability assessment](portability-assessment.md), [exit strategy](exit-strategy.md), [concentration risk assessment](concentration-risk.md)

## 1. What this register is

Under DORA, Lumina Pay keeps a register of information on all its contractual arrangements for ICT services, and submits it to the CSSF, which forwards it to the European Supervisory Authorities. Its templates are set by Commission Implementing Regulation (EU) 2024/2956 (Annex I: columns and instructions; Annex II: licensed activities; Annex III: types of ICT services, S01 to S19).

This document keeps the official template and column codes, so that each value can be transcribed into the submission format. It covers the templates that carry TerraCloud's content: B_01.01, B_02.01, B_02.02, B_05.01, B_05.02, B_06.01 and B_07.01. The remaining templates describe the entities in scope (B_01.02), the branches (B_01.03), and the group and intra-group structure: for a single entity without branch nor group, B_01.02 holds Lumina Pay alone, and they are not reproduced.

**Submission format.** The CSSF receives the register as an xBRL-CSV report package (one CSV file per template, with `report.json`, `parameters.csv` and `FilingIndicator.csv`), through its eDesk portal. Producing that package is out of scope.

**Fictional entity.** Lumina Pay does not exist: it has no LEI, licence or contracts. Its own identifiers are placeholders. Provider identifiers are left to be looked up in the GLEIF database at submission time: none is invented here.

### Status of each value

| Mark | Meaning |
|---|---|
| ✓ | Documented or measured in the repository |
| ◐ | To be confirmed from the contract, the invoice or the licence (procurement or compliance data, not engineering data) |
| ✗ | Assessment not performed |

## 2. Scope

| Dependency (dependency map) | Recorded? | Reason |
|---|---|---|
| Microsoft Azure, Microsoft Entra ID | Yes, TC-ICT-001 | Hosting and identity of the critical function, under one Microsoft agreement |
| GitHub (repository, Actions, OIDC issuer) | Yes, TC-ICT-002 | Code, CI/CD and token issuer of the critical function; separate agreement with GitHub |
| Terraform CLI and `azurerm` provider (HashiCorp) | Yes, TC-ICT-003 | Licensed software and registry the rebuild depends on |
| Docker Hub (`python:3.12-slim`) | Yes, TC-ICT-004 | Online service supplying the base image of the application |
| PyPI (application dependencies) | **No** | Open-source packages from a community index, without a contractual arrangement for an ICT service; tracked as software supply chain risk, not as an ICT arrangement |
| Third-party GitHub Actions (six actions) | **No** | Open-source code run inside GitHub Actions (TC-ICT-002), without an arrangement with their publishers; tracked as software supply chain risk |

## 3. B_01.01 — Entity maintaining the register

| Column | Name | Value | |
|---|---|---|---|
| B_01.01.0010 | LEI of the financial entity maintaining the register of information | `<LEI of Lumina Pay>` | ◐ fictional |
| B_01.01.0020 | Name of the financial entity | Lumina Pay S.A. (fictional) | ◐ |
| B_01.01.0030 | Country of the financial entity | LU | ✓ |
| B_01.01.0040 | Type of financial entity | Payment institution (exact label from the closed list) | ◐ |
| B_01.01.0050 | Competent authority | CSSF (Commission de Surveillance du Secteur Financier) | ✓ |
| B_01.01.0060 | Date of the reporting | Reference date set by the CSSF for the submission | ◐ |

## 4. B_02.01 — Contractual arrangements, general information

| B_02.01.0010 Reference | B_02.01.0020 Type | B_02.01.0030 Overarching reference | B_02.01.0040 Currency | B_02.01.0050 Annual expense, past year | |
|---|---|---|---|---|---|
| TC-ICT-001 (Microsoft Azure and Entra ID) | Standalone arrangement | Not applicable | EUR | From Azure Cost Management, last 12 months | ◐ |
| TC-ICT-002 (GitHub) | Standalone arrangement | Not applicable | EUR | 0 (free plan) | ✓ |
| TC-ICT-003 (HashiCorp Terraform) | Standalone arrangement | Not applicable | EUR | 0 | ✓ |
| TC-ICT-004 (Docker Hub) | Standalone arrangement | Not applicable | EUR | 0 (free use) | ✓ |

## 5. B_02.02 — Contractual arrangements, specific information

One row per arrangement, function and type of ICT service. Every row supports function F1, which is critical: the conditional columns are therefore all required.

| Column | TC-ICT-001 S18 | TC-ICT-001 S17 | TC-ICT-001 S19 | TC-ICT-002 S19 | TC-ICT-003 S13 | TC-ICT-004 S19 |
|---|---|---|---|---|---|---|
| Services covered | App Service, Container Registry, Key Vault, Log Analytics, Application Insights | Virtual network, NSGs, private endpoint, Storage (state backend) | Microsoft Entra ID | Repository, Actions, environments, OIDC issuer | Terraform CLI, `azurerm` provider, registry | Base image pulls |
| 0020 LEI of the financial entity | `<LEI of Lumina Pay>` | same | same | same | same | same |
| 0030 / 0040 Provider code, type | see B_05.01 | same | same | see B_05.01 | see B_05.01 | see B_05.01 |
| 0050 Function identifier | F1 | F1 | F1 | F1 | F1 | F1 |
| 0060 Type of ICT services | S18 Cloud services: PaaS | S17 Cloud services: IaaS | S19 Cloud services: SaaS | S19 Cloud services: SaaS | S13 Software licencing (excluding SaaS) | S19 Cloud services: SaaS |
| 0070 Start date | Subscription start ◐ | same ◐ | same ◐ | Repository creation ◐ | First use ◐ | First use ◐ |
| 0080 End date | 9999-12-31 | 9999-12-31 | 9999-12-31 | 9999-12-31 | 9999-12-31 | 9999-12-31 |
| 0090 Reason of termination | — (not terminated) | — | — | — | — | — |
| 0100 / 0110 Notice periods (entity / provider) | From the agreement ◐ | ◐ | ◐ | ◐ | ◐ | ◐ |
| 0120 Governing law | From the agreement ◐ | ◐ | ◐ | ◐ | ◐ | ◐ |
| 0130 Country of provision | DE ✓ | DE ✓ | ◐ (global service) | US ◐ | Not applicable: runs on the CI runners and the workstation | US ◐ |
| 0140 Storage of data | Yes ✓ | Yes ✓ | Yes ✓ | Yes ✓ | No ✓ | No ✓ |
| 0150 Location of data at rest | DE ✓ | DE ✓ | ◐ (tenant data location) | US ✓ | — | — |
| 0160 Location of processing | DE ✓, plus provider support access ◐ | DE ✓ | ◐ | US ✓ | — | — |
| 0170 Sensitiveness of data | High ✓ | High ✓ | Medium ✓ | Low ✓ | — | — |
| 0180 Level of reliance | Full reliance ✓ | Full reliance ✓ | Full reliance ✓ | Material reliance ✓ | Low reliance ✓ | Low reliance ✓ |

Justifications:

- **Sensitiveness High (TC-ICT-001):** the state holds `sensitive` values in clear text, the vault holds the application secret, and the Key Vault audit log records administrators' identities and IP addresses (dependency map).
- **Sensitiveness Low (TC-ICT-002):** the repository becomes public at L10; the GitHub secrets hold identifiers, none of which is a credential (dependency map).
- **GitHub stores GitHub.com data in the United States by default**; EU data residency exists only with GitHub Enterprise Cloud, which the free plan does not include.
- **Reliance Material (TC-ICT-002):** the payment service keeps running without GitHub, but it can no longer be changed nor rebuilt.
- **Reliance Low (TC-ICT-003, TC-ICT-004):** OpenTofu is a drop-in fork of Terraform; the built images stay in the container registry, so only the next build depends on Docker Hub.
- **Recovery region:** France Central (concentration risk assessment) is a designated target, not a current country of provision: it is not reported.

## 6. B_05.01 — ICT third-party service providers

| Column | Microsoft | GitHub | HashiCorp | Docker |
|---|---|---|---|---|
| 0010 Identification code | GLEIF lookup ◐ | GLEIF lookup ◐ | GLEIF lookup ◐ | GLEIF lookup ◐ |
| 0020 Type of code | LEI | LEI | LEI | LEI |
| 0050 / 0060 Legal name | Microsoft Ireland Operations Limited ◐ (the contracting and billing entity is the one on the invoice) | GitHub, Inc. ◐ | HashiCorp, Inc. ◐ | Docker, Inc. ◐ |
| 0070 Type of person | Legal person | Legal person | Legal person | Legal person |
| 0080 Country of headquarters | IE ◐ | US | US | US |
| 0090 / 0100 Currency, total annual expense | EUR, from Azure Cost Management ◐ | EUR, 0 | EUR, 0 | EUR, 0 |
| 0110 / 0120 Ultimate parent, code type | Microsoft Corporation, LEI ◐ | Microsoft Corporation, LEI ◐ | International Business Machines Corporation, LEI ◐ | ◐ |

Microsoft and GitHub share their ultimate parent: this is the concentration that the concentration risk assessment rates (section 5). HashiCorp belongs to IBM since IBM completed its acquisition on 2025-02-27.

## 7. B_05.02 — ICT service supply chains

| 0010 Reference | 0020 Type of ICT services | 0030 / 0040 Provider | 0050 Rank | 0060 / 0070 Recipient |
|---|---|---|---|---|
| TC-ICT-001 | S18, S17, S19 | Microsoft (B_05.01) | 1 | Not applicable |
| TC-ICT-002 | S19 | GitHub (B_05.01) | 1 | Not applicable |
| TC-ICT-003 | S13 | HashiCorp (B_05.01) | 1 | Not applicable |
| TC-ICT-004 | S19 | Docker (B_05.01) | 1 | Not applicable |

**Rank 2 and beyond: ✗ not assessed.** The subcontractors of each provider (Microsoft publishes a list of its subprocessors) were not reviewed.

## 8. B_06.01 — Functions

| Column | Name | F1 | |
|---|---|---|---|
| B_06.01.0010 | Function identifier | F1 | ✓ |
| B_06.01.0020 | Licensed activity | Activities listed in Annex I to Directive (EU) 2015/2366; the exact payment service follows Lumina Pay's licence | ◐ |
| B_06.01.0030 | Function name | Cross-border payment platform | ✓ |
| B_06.01.0040 | LEI of the financial entity | `<LEI of Lumina Pay>` | ◐ |
| B_06.01.0050 | Criticality or importance assessment | Yes | ✓ |
| B_06.01.0060 | Reasons for criticality or importance | Carries Lumina Pay's regulated payment service: its disruption stops clients' cross-border transfers. | ✓ |
| B_06.01.0070 | Date of the last assessment | 2026-12-14 (dependency map) | ✓ |
| B_06.01.0080 | Recovery time objective (hours) | **1** | to decide |
| B_06.01.0090 | Recovery point objective (hours) | **0** (not defined) | to decide |
| B_06.01.0100 | Impact of discontinuing the function | High | ✓ |

RTO and RPO are objectives set by the management body, not measurements. The proposal: an RTO of 1 hour, met by the service RTO measured during M5 (32 min 43 s) and, narrowly, by the posture RTO (58 min 59 s); no RPO, reported as 0 ("not defined"), because the export that sets the recovery point is manual and has no cadence.

## 9. B_07.01 — Assessment of the ICT services supporting F1

| Column | TC-ICT-001 Microsoft | TC-ICT-002 GitHub | TC-ICT-003 HashiCorp | TC-ICT-004 Docker Hub |
|---|---|---|---|---|
| 0040 Type of ICT services | S18, S17, S19 | S19 | S13 | S19 |
| 0050 Substitutability | Highly complex | Medium complexity | Easily substitutable | Easily substitutable |
| 0060 Reason | Difficulties in migrating: policies, detection and the managed identity must be redesigned (portability assessment, rated High) | — | — | — |
| 0070 Date of the last audit | 9999-12-31 (none) | 9999-12-31 (none) | 9999-12-31 (none) | 9999-12-31 (none) |
| 0080 Existence of an exit plan | Yes ([exit strategy](exit-strategy.md)) | Yes (same, provider group Microsoft) | No | No |
| 0090 Possibility of reintegration | Highly complex | Difficult | Easy | Easy |
| 0100 Impact of discontinuing | High | Medium | Low | Low |
| 0110 Alternative providers identified | Assessment not performed | Assessment not performed | Yes | Assessment not performed |
| 0120 Identification of alternatives | — | — | OpenTofu (Linux Foundation) | — |

Justifications:

- **No audit:** Lumina Pay has audited none of its providers. The providers' own certifications are not an audit by the entity; the column records the latter.
- **Reintegration Easy (TC-ICT-003, TC-ICT-004):** the Terraform binaries and providers can be pinned and mirrored; the base image can be kept in the platform's own container registry.
- **Alternatives for Microsoft and GitHub: not performed.** The alternative architecture on another provider (L9 SHOULD) was dropped on 2026-12-18: no alternative provider has been assessed for the critical arrangement.
- **Impact Medium (TC-ICT-002):** the service runs, but no change, fix or rebuild is possible until GitHub returns or is replaced.

## 10. Gaps

| Gap | Owner |
|---|---|
| Every ◐ value: contract data (dates, notice periods, governing law), legal identifiers (GLEIF), billing entity and annual cost | Procurement, compliance |
| RTO and RPO of F1 are proposals, not decisions | Management body |
| Supply chain beyond rank 1 not reviewed | Platform engineer |
| No exit plan for TC-ICT-003 and TC-ICT-004 (low impact, easily substitutable) | Platform engineer |
| No alternative provider assessed for Microsoft and GitHub | Management body (alternative architecture dropped) |
| No audit of any provider | Compliance |