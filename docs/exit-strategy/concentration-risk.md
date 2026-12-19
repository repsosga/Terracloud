# TerraCloud concentration risk assessment

- Status: accepted (L9 SHOULD, DORA pillar 4 — ICT third-party risk)
- Date: 2026-12-17
- Owner: platform engineer (assessment); decision on the residual risk: Lumina Pay management body
- Review: yearly, after any change of the region, of the provider or of the dependency map, and before any planned exit
- Inputs: [dependency map](dependency-map.md), [portability assessment](portability-assessment.md), [exit strategy](exit-strategy.md), [M5 rebuild report](m5-rebuild-report.md), ADR 0001 (primary region)

## 1. Purpose and scope

Article 29 of DORA asks a financial entity to check whether its ICT arrangements for critical or important functions lead to contracting a provider that is not easily substitutable, or to several arrangements with the same provider or with closely connected providers. The roadmap adds one question: what happens if the chosen region becomes unavailable?

The critical function is the cross-border payment platform. Concentration is assessed at three levels:

| Level | Question |
|---|---|
| Availability zone | One datacenter group of Germany West Central is lost |
| Region | Germany West Central is lost, or stops accepting deployments for the subscription |
| Provider group | Microsoft (Azure, Microsoft Entra ID, GitHub) fails, suspends the access or must be left |

## 2. Measured facts

Collected on 2026-12-17 with `scripts/l9/concentration-facts.sh` (evidence `evidence/concentration-facts-20261217T210755Z`, sealed) and `scripts/l9/recovery-region-check.sh` (evidence `evidence/recovery-region-francecentral-20261217T221422Z`, sealed).

| Fact | Value |
|---|---|
| Resource groups | 4, all in Germany West Central: `rg-lp-tc-d-gwc-001`, `rg-lp-tc-d-gwc-sec-001`, `rg-lp-tc-state-gwc-001`, `NetworkWatcherRG` |
| Resources | 31: 12 in Germany West Central, 19 global; none pinned to a zone |
| State backend | `lptcstategwc001<sfx>`, `Standard_ZRS`, no secondary region |
| App Service plan | `P1v3` declared; the code declares neither `zone_balancing_enabled` nor `worker_count` (ephemeral layer destroyed at the time of the check) |
| Log Analytics workspace | `log-lp-tc-d-gwc-001`: replication property absent (API 2025-02-01), never enabled |
| Region in the code | Default of `environments/dev/variables.tf`; **literal value** in `environments/dev/resource-group.tf`, which bypasses the variable; `governance/policies/policy.tf`; `bootstrap/create-state-backend.sh`, `bootstrap/guard-alerts.sh` and three scripts (`scripts/f6/t2-t4-deny-retest.sh`, `scripts/m5/m5-rebuild.sh`, `scripts/t6-detection-test.sh`) |
| Region code `gwc` in names | 37 files (Terraform roots, backends, bootstrap, workflows, scripts), per the naming convention (ADR 0004) |
| Location restriction by policy | Audit only, nothing blocked (rerun on 2026-12-19, evidence `evidence/concentration-facts-20261219T035215Z`, sealed): the custom definition `Allowed Locations` (`governance/policies/policy.tf`), assigned at subscription scope, has the rule `location` `notEquals` `germanywestcentral` and the effect `audit`, with no parameter; no assignment has a location parameter. The run of 2026-12-17 reported none: it searched only the repository, for the JSON form of the rule, which `policy.tf` does not use, and did not read the definitions in Azure |
| Paired region | Germany North, reported by the subscription; access-restricted (Microsoft region list) |
| European regions visible | 17, including the four restricted ones (Germany North, France South, Norway West, Switzerland West): visible is not accessible |

## 3. Zone loss

| Service | Behaviour on the loss of one zone | Source |
|---|---|---|
| App Service plan and web app | **Can stop.** Zone redundancy needs a Premium v2 to v4 plan, at least two instances and zone redundancy enabled; the code requests none of it | Microsoft, App Service reliability; section 2 |
| Container registry (Basic) | Keeps working: zone redundancy is on by default for every tier in regions with zones | Microsoft, Container Registry zone redundancy |
| Key Vault | Keeps working: contents replicated within the region by Microsoft | Microsoft, Key Vault reliability |
| State backend | Keeps working: ZRS | Section 2 |
| Log Analytics, Application Insights, network | Not assessed | — |

**Finding Z1.** The payment service is the only measured single point of failure at zone level: the platform around it survives a zone loss, the application does not. The fix is mechanical (`zone_balancing_enabled = true`, two instances), its cost is not: two P1v3 instances double the plan's price (USD 0.178 per hour per instance, measured on 2026-08-28, ADR 0001). Not applied: the dev environment runs one instance by budget decision. Added to the backlog as a production requirement.

## 4. Region loss

### 4.1 What stops, what survives

| Stops | Survives |
|---|---|
| The 12 regional resources: web app, plan, registry, vault, workspace, Application Insights, identity, network, private endpoint | Microsoft Entra ID: the CI identities and their federated credentials are tenant objects, not regional |
| The state backend (ZRS, no secondary) and every Terraform state in it | GitHub: repository, workflows, environments |
| Control-plane operations on the four resource groups, whose metadata is held in the region; Azure Resource Manager may reroute to a backup region, but operations whose backing store is not replicated stay unavailable | The 19 global resources (alert rules, action groups) and the subscription-level objects (custom roles, role and policy assignments at subscription scope) |
| The logs since the last export | The offline export (USB drive) and its passphrase |

### 4.2 What Microsoft recovers, and why the plan does not rely on it

| Service | Microsoft-managed recovery |
|---|---|
| Key Vault | Asynchronous replication to Germany North. Failover is decided by Microsoft, may take several hours, and leaves the vault read-only; a private endpoint may need up to 20 more minutes |
| Container registry | Data may be stored in the paired region, but is not recovered automatically after a regional outage; geo-replication needs the Premium tier |
| State backend, Log Analytics | None (ZRS; workspace replication never enabled, and not retroactive) |

The recovery plan does not wait for Microsoft: it rebuilds in a designated region from the repository and the offline export, as proven in the same region by M5.

### 4.3 Recovery region

**Decision (2026-12-17): France Central.**

| Option | Outcome |
|---|---|
| **France Central** | **Chosen.** EU, three availability zones, lowest latency measured in ADR 0001. Necessary conditions met on 2026-12-17: region and zones visible, the 11 regional resource types offered with their providers registered, P1v3 Linux offered, `Standard_ZRS` unrestricted |
| Germany North (paired region) | Rejected: access-restricted (a support request, subject to review), no availability zones. Its only advantage, the managed Key Vault replication, is not used by the plan |
| Another EU region with zones | Not needed while France Central meets the conditions; Sweden Central is the next candidate (higher latency) |
| No designated region | Rejected: the choice would be made during the incident, with no prepared plan |

**Not proven:** capacity and quota. Only a deployment proves them: West Europe was visible and offered, and refused new deployments for the subscription on 2026-09-28 (ADR 0001).

### 4.4 Blockers to a rebuild in France Central

1. **The region is not one variable.** `resource-group.tf` holds a literal location that ignores `var.location`; the bootstrap scripts and the governance root hold their own.
2. **Names encode the region**, in 37 files, backends included. Leaving `gwc` in the names of resources running in France Central would make every name misleading.
3. **Globally unique names stay taken.** The storage account, the registry and the vault have global DNS names; as long as the originals exist in the lost region, even unreachable, a rebuild elsewhere needs new names, and every file that references them changes.
4. **The states are lost with the backend.** A new backend starts empty. The resources that survive the region (subscription-level roles and assignments, global alerts) would then collide with Terraform, as the orphaned diagnostic setting did during M5: they must be imported, or their states restored from the export, which dates from 2026-12-15 and predates the M5 rebuild. Not tested.
5. **The CI role assignments are scoped to the old resource groups.** `create-ci-identities.py` reports them as PENDING and recreates them once the new groups exist.
6. **The location policy reports the rebuild as non-compliant.** By its rule (§2), the `Allowed Locations` assignment reports every resource it evaluates whose location is not `germanywestcentral`, and that value is a literal in the governance root (item 1): resources rebuilt in France Central would be reported non-compliant. The effect is `audit`, so the rule does not block the deployment. Not tested: nothing was deployed in France Central.

**Duration: not measured.** M5 brought the service back in 32 min 43 s with the code ready for the region. A region change adds the code changes of items 1 to 3 first; no figure is given.

**Recovery point:** images and the secret: none lost since the export; logs: everything after the last export (2026-12-15); states: see item 4.

### 4.5 The region can also be lost without an outage

On 2026-09-28, West Europe refused new deployments for this subscription (ADR 0001). The same event in Germany West Central would leave the running platform up but block any rebuild in place, including the M5 procedure. The response is the same as for a region loss: rebuild in France Central.

## 5. Provider group concentration

| Article 29 test | Assessment |
|---|---|
| Provider not easily substitutable | **Partly.** The workload is portable (standard container image, Low lock-in); the controls are not (Azure Policy, security detection and the managed identity are rated High in the portability assessment and must be redesigned elsewhere) |
| Several arrangements with the same or closely connected providers | **Yes.** Hosting (Azure), identity (Microsoft Entra ID), code, CI and token issuer (GitHub) belong to one group. One provider-level event (account suspension, tenant compromise, legal or sanctions constraint) reaches all of them at once |
| Sector-level concentration | Microsoft Ireland Operations Limited is one of the 19 critical ICT third-party providers designated by the European Supervisory Authorities on 2025-11-18: it is under direct EU oversight, and the dependency is shared by much of the sector |

Existing mitigations: OIDC federation without any stored secret; an offline, encrypted export, verified and restored (M5); a documented exit strategy with triggers.

Gaps, listed in the exit strategy:

- **No offline copy of the repository: accepted, not planned** (decision of 2026-12-18). The stressed exit depends on GitHub, that is on Microsoft, for the infrastructure code; the export covers the data, not the code.
- **A single offline copy of the export:** open action.

**Assessment of the residual risk: accepted, with a known gap.** For a single-team platform, splitting hosting, identity and CI across providers would cost more than the risk it removes; the exit strategy is the control. The missing offline copy of the repository is accepted as a known gap. The acceptance is reviewed if a trigger of the exit strategy occurs. Decision of the management body.

## 6. Summary

| # | Level | Scenario | Impact on the payment service | Mitigation in place | Gap | Status |
|---|---|---|---|---|---|---|
| Z1 | Zone | Loss of one zone | Service may stop | Registry, vault, state survive | Plan not zone-redundant | Backlog (production requirement) |
| R1 | Region | Loss of Germany West Central | Service and posture stop; state lost | Offline export; rebuild proven in place (M5) | Region and names hard-coded; states; duration not measured | Recovery region designated; blockers in backlog |
| R2 | Region | Region refuses new deployments | Running service unaffected; no rebuild in place | Same as R1 | Same as R1 | Same as R1 |
| R3 | Region | Recovery region unusable | No recovery target | Necessary conditions checked | Capacity and quota not proven | Backlog: deployment proof |
| P1 | Provider | Microsoft group event | Hosting, identity, code and CI stop together | Exit strategy; offline export | No offline repository copy (accepted); one export copy | Accepted, with a known gap |

## 7. Limits

- **No failover was tested.** Every statement about France Central rests on the read-only check; nothing was deployed there.
- **Zone behaviour of Log Analytics, Application Insights and the network was not assessed.**
- **Microsoft's statements are taken as published** (reliability guides, region list); they were not tested.
- **The decision on the residual provider risk belongs to Lumina Pay's management body**; this document proposes it.