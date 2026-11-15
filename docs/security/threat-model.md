# Threat model — TerraCloud (development environment)

- Status: current
- Date: 2026-11-03
- Last updated: 2026-11-15
- Method: STRIDE applied per trust boundary
- Related: ADR-0003, ADR-0005, ADR-0006, ADR-0007, ADR-0008, ADR-0009, ADR-0011, ADR-0013, ADR-0014

## 1. Scope and assumptions

**In scope**
- Development environment in Germany West Central: resource groups
  `rg-lp-tc-d-gwc-001`, `rg-lp-tc-d-gwc-sec-001` and `rg-lp-tc-state-gwc-001`
  — analysed and tested.
- CI/CD pipeline: GitHub Actions workflows and their OIDC federation with
  Microsoft Entra ID (`app-lp-tc-ci`, `app-lp-tc-ci-plan`), boundaries F2,
  F3, F4 and F8 — analysed and tested.
- Administrative access: the administrator account, a personal Microsoft
  account invited into the tenant, holds the Owner role at subscription scope.
  Key Vault access goes through `kv-admin-session.sh` (ADR-0009), which opens
  the vault just-in-time on the network only. Boundaries F6 and F11
  — analysed, not tested: exercising it would require compromising the only
  Owner account of the subscription, and the outcome is known in advance
  since the Owner role has no restriction to verify.

**Out of scope**
- Production environment — not deployed; its expected differences
  (separate state, purge protection, restricted access) are listed in the
  project limitations.
- Compromise of the providers themselves (Microsoft Entra ID token issuance,
  GitHub Actions OIDC token signing) — provider responsibility under the
  shared responsibility model; the corresponding trust is stated as
  assumptions below.
- Volumetric DDoS protection beyond the Azure default — the free DDoS
  infrastructure protection covers layer 3 and 4 attacks, and the Web App
  runs on multi-tenant App Service with no public IP resource of its own.
  Layer 7 attacks would require a WAF; this residual risk is accepted
  (section 6) and an outage is detected, not prevented, by the availability
  test and its Sev1 alert (ADR-0014).
- Application code logic (SAST/DAST) — image and dependency vulnerabilities
  are already covered by Trivy (L1); the only endpoint, `/health`, takes no
  input, requires no authentication and returns no data. To be revisited as
  soon as an endpoint handling user input is added.

**Assumptions**
- Microsoft Entra ID issues and validates tokens correctly. All identity
  controls (OIDC federation, managed identities, the administrator's MFA)
  rely on it; if it failed, boundaries F2, F3 and F11 would no longer hold.
- Azure enforces RBAC role assignments and ABAC conditions as declared.
  Scenario S1 tests the configuration on one case, not the authorization
  engine itself; if enforcement failed, the CI least-privilege model (F3)
  would collapse.
- Only GitHub can sign OIDC tokens for this repository. If an attacker could
  forge them, the `main` branch condition of the federated credential would
  be meaningless and the CI identity could be assumed without stealing
  anything (F2).
- Azure enforces network controls as declared (Key Vault firewall, NSGs,
  private endpoint). The L4 evidence verifies the outcome on one path, not
  the mechanism; if enforcement failed, the vault data plane would become
  reachable from the Internet (F6).

## 2. Architecture and trust boundaries

```mermaid
flowchart LR
  subgraph Internet["Internet (untrusted)"]
    user[Client]
    contrib[PR contributor]
  end
  subgraph Upstream["Upstream sources"]
    upstream[Docker Hub, PyPI,<br/>GitHub Actions]
  end
  subgraph Admin["Administrator workstation"]
    adm[Owner account]
  end
  subgraph GitHub["GitHub Actions"]
    pr[PR workflow<br/>app-lp-tc-ci-plan]
    main[main workflow<br/>app-lp-tc-ci]
  end
  subgraph Entra["Microsoft Entra ID"]
    sts[Token exchange]
  end
  subgraph ARM["Azure Resource Manager"]
    arm[RBAC + ABAC]
  end
  subgraph State["rg-lp-tc-state-gwc-001"]
    tfstate[(tfstate)]
  end
  subgraph Dev["rg-lp-tc-d-gwc-001"]
    app[Web App<br/>id-lp-tc-d-gwc-001]
    subgraph VNet["VNet"]
      pep[Key Vault private endpoint]
    end
    kv[(Key Vault)]
    acr[(ACR Basic, public)]
  end
  user -- F1 --> app
  contrib -- F8 --> pr
  main -- F2 --> sts
  pr -- F2 --> sts
  sts -- F3 --> arm
  main -- F4 --> tfstate
  app -- F7 --> pep
  pep -- F5 --> kv
  user -. F6 denied .-> kv
  upstream -- F9 --> main
  main -- F10 push --> acr
  acr -- F10 pull --> app
  adm -- F11 --> arm
  adm -. F6 just-in-time .-> kv
```

| ID | Boundary | From → to | What crosses it |
|----|----------|-----------|-----------------|
| F1 | Internet → Web App | anonymous → exposed workload | HTTP requests (`/health` only) |
| F2 | GitHub Actions → Entra ID | public runner → CI identity | OIDC token exchanged for an Azure access token |
| F3 | Entra ID → Azure Resource Manager | authenticated → authorized | Access token, evaluated against RBAC and ABAC |
| F4 | CI → Terraform state | CI identity → `tfstate` container | State read and write |
| F5 | Web App → Key Vault | workload → secrets | Key Vault reference resolution through the private endpoint |
| F6 | Internet → Key Vault data plane | public → vault | Denied: public network access disabled |
| F7 | Web App → VNet | compute → private network | Outbound traffic through VNet integration |
| F8 | Pull request → CI | unreviewed code → privileged execution | Workflow run with the read-only plan identity |
| F9 | Upstream sources → CI build | third-party code → build environment | Base image, Python packages and GitHub Actions; filtered by Trivy for known vulnerabilities only |
| F10 | CI → Container Registry → Web App | built image → executed workload | Image push (`AcrPush`, OIDC, public endpoint, ADR-0007) and pull (`AcrPull`, managed identity, ADR-0005); commit SHA tags are not immutable (ADR-0006) |
| F11 | Administrator workstation → Azure Resource Manager | personal Microsoft account → Owner at subscription scope | Interactive sign-in (passkey or Authenticator), then portal and CLI operations with no ABAC condition |

## 3. Assets

Impact is rated as if the architecture carried Lumina Pay production data,
since the development environment is its blueprint and holds no real data.

| Asset | Location | Impact (C / I / A) | Rationale |
|-------|----------|--------------------|-----------|
| Application secrets | Key Vault | C: **High** · I: Medium · A: Medium | Confidentiality: a leaked secret can be used outside the Web App, beyond the reach of Azure alerts, until it is rotated. Integrity requires write access the Web App does not have; unavailability only affects the Web App when it is recreated |
| Terraform state | `tfstate` container | C: Medium · I: **High** · A: High | Integrity: the state drives what the pipeline creates and destroys (S2). Confidentiality is medium: the state stores `sensitive` values such as `site_credential` in clear text, but Kudu is closed to the network (ADR-0010, ADR-0011) |
| CI identity `app-lp-tc-ci` | Entra ID | C: Medium · I: **High** · A: High | Integrity: it can rewrite the Terraform state, push images under existing tags and change Azure Policy at subscription scope. No stored secret thanks to OIDC; it can still read the state and reach the secrets indirectly by attaching the managed identity `id-lp-tc-d-gwc-001` to another resource (S3). It can still delete durable resources (S2) |
| Managed identity `id-lp-tc-d-gwc-001` | `rg-lp-tc-d-gwc-001` | C: **High** · I: Low · A: Medium | Confidentiality: whoever can attach it to another resource inherits its Key Vault Secrets User role and reads the secrets (S3). No credential to steal: Azure manages it. Integrity is limited to publishing telemetry (Monitoring Metrics Publisher); if it is deleted, the Web App can no longer pull its image or resolve its Key Vault references |
| Container images | ACR | C: Low · I: **High** · A: Low | Integrity: an image pushed under an existing commit SHA tag is executed by the Web App with the managed identity, bypassing the pull request review and the Trivy scan (F10, ADR-0006). Confidentiality is low because images contain no secrets, customer data or personal data (ADR-0007). If images are deleted, they can be rebuilt from Git |
| Audit logs | `log-lp-tc-d-gwc-001` | C: Medium · I: Medium · A: **High** | Availability: disabling the diagnostic setting stops the evidence flow, so later actions go unrecorded (S1, detected by ADR-0013). Records are append-only and purging them requires a dedicated role. Confidentiality is medium because logs contain caller identities and IP addresses, which are personal data under GDPR |
| Guard alerts | `rg-lp-tc-d-gwc-sec-001` | C: Low · I: **High** · A: High | Integrity: silently changing an alert rule or its action group blinds detection without anyone noticing; metric alerts are not yet monitored by the guard (backlog). Confidentiality is low because the alert configuration is published in the repository by design |
| Administrator account | Entra ID (personal Microsoft account) | C: High · I: **High** · A: High | Integrity: Owner at subscription scope with no condition; it can remove locks, rewrite the ABAC condition and disable the guard itself (F11). Passwordless sign-in (verified 2026-11-10) protects sign-in, not a stolen session. Availability is high because it is the only Owner account: losing it locks out administration |

## 4. STRIDE analysis

Only threats that are plausible in this architecture are listed.

| ID | Boundary | STRIDE | Threat | Existing control | Gap / residual risk | Treatment |
|----|----------|--------|--------|------------------|---------------------|-----------|
| T1 | F3 | E | Stolen CI token used to grant itself `Key Vault Secrets User` | ABAC condition restricts role assignments to principal `id-lp-tc-d-gwc-001` | Depends on no other CI role holding unconditioned `roleAssignments/write` | Tested in S1 |
| T2 | F3 | E | Stolen CI token used to attach `id-lp-tc-d-gwc-001` to an attacker-controlled resource and inherit its Key Vault access | None preventive; an Activity Log alert is planned (ADR-0005) | The `Microsoft.ManagedIdentity/userAssignedIdentities/assign/action` operation is not covered by the ABAC condition | Tested in S3 |
| T3 | F4 | T | Poisoned state entry pointing to a real resource absent from the code makes the pipeline delete it at the next apply | None preventive: the apply workflow runs `terraform apply -auto-approve` on the plan it has just produced, with no approval gate; state versioning restores the state file, not the deleted resource | The CI still holds `delete` on durable resources; `prevent_destroy` would not apply because the resource is absent from the code | Tested in S2 |
| T4 | F3 | R | Stolen CI token used to delete the Key Vault diagnostic setting so that later reads go unrecorded | Activity Log alert on `Microsoft.Insights/diagnosticSettings/write` (ADR-0013) | Detection only: actions taken during the detection delay (3 to 14 minutes measured) are not prevented | Tested in S1 |
| T5 | F3 | I | Stolen CI token used to open the Key Vault firewall and read secrets from the Internet | Activity Log alert on `Microsoft.KeyVault/vaults/write` (ADR-0013); reading also requires the `Key Vault Secrets User` role, blocked by the T1 control | None on its own: opening the network grants no read access while T1 holds | Tested in S1 |
| T6 | F10 | T | Image pushed under an existing commit SHA tag is executed by the Web App at its next recreation | `AcrPush` is only granted to the CI identity, through OIDC; images are referenced by tag, not by digest (ADR-0006) | The push bypasses the pull request review and the Trivy scan; no alert on registry pushes yet (ADR-0007) | Backlog |
| T7 | F9 | I | Compromised third-party GitHub Action reads the CI OIDC token during a run and reuses it | None: actions are referenced by mutable version tags | Any action runs with access to the CI token | Backlog |
| T8 | F8 | E | Malicious pull request runs code with a privileged identity | Pull request workflows use the read-only identity `app-lp-tc-ci-plan` (ADR-0008) with `terraform plan -lock=false` | The plan identity can still read the state | Mitigated |
| T9 | F11 | S | Stolen administrator session gives Owner access to the whole subscription | Passwordless sign-in with a passkey (verified 2026-11-10); ADR-0013 alerts fire for any caller | MFA protects sign-in, not a stolen session; Owner is permanent (no PIM) and can remove the locks and alerts | Accepted (section 6) |
| T10 | F1 | D | HTTP flood at layer 7 exhausts the Web App | Azure DDoS infrastructure protection (layers 3 and 4); availability test with its Sev1 alert | No WAF and no rate limiting | Accepted (section 6) |
| T11 | F3 | T | Stolen CI token used to modify or delete policy assignments at subscription scope, removing governance guardrails such as allowed regions and mandatory tags | None | The `TerraCloud Terraform Policy Manager` role is not restricted by any condition, and no alert watches `Microsoft.Authorization/policyAssignments/write` or `/delete` | Backlog |
| T12 | F3 | T | Stolen CI token used to modify the availability metric alert (threshold or action group) so that an outage goes unnoticed | The guard alerts on `Microsoft.Insights/activityLogAlerts/write` and `Microsoft.Insights/actionGroups/write` (ADR-0013) | `Microsoft.Insights/metricAlerts/write` is not monitored; the CI must keep this permission because it recreates the alert with the ephemeral layer | Backlog |

## 5. Selected scenarios

A threat is selected for execution when it targets an asset rated High
(section 3), its outcome is uncertain, and it can be executed safely in the
development environment under written rules of engagement.

| Scenario | Threats | Expected result | Why this one |
|----------|---------|-----------------|--------------|
| S1 — Stolen CI token reads secrets | T1, T4, T5 | Role assignment refused by the ABAC condition; diagnostic setting deletion and firewall opening detected by ADR-0013 alerts, with delays measured | Tests the strongest existing control (negative test) |
| S2 — Poisoned state deletes a resource through the pipeline | T3 | Succeeds: the CI still holds `delete`; replayed after removing it, the deletion is refused | Proves a known gap, then measures its remediation |
| S3 — Managed identity abuse | T2 | The identity attachment succeeds and goes undetected today; reading the secrets still requires a network path to the vault | Exploits the control that is absent, not the one that is present |

**Not selected**
- T9 (administrator session): the outcome is known and executing it would
  compromise the only Owner account (section 1).
- T10 (HTTP flood): denial-of-service testing is prohibited by Microsoft's
  penetration testing rules of engagement.
- T6, T7, T11, T12: the outcome is known, they would succeed; they are
  remediated first and tested after remediation.
- T8: mitigated by the read-only plan identity (ADR-0008).

## 6. Accepted risks

| Risk | Decision | Compensating controls | Revisit when |
|------|----------|-----------------------|--------------|
| Public container registry endpoint | ADR-0007 | Identity-only access (`AcrPush` through OIDC, `AcrPull` through the managed identity), Trivy scan before push | Images contain sensitive data or secrets, or a client, an auditor or the CSSF requires network isolation of the registry |
| Shared CI identity across environments | ADR-0003 | RBAC scoped to resource groups, separate Terraform states | Production access must be restricted to a smaller group of operators |
| Public network access to the Terraform state account | ADR-0011 | Data access through Entra ID only (shared key and anonymous access disabled), data-plane roles scoped to the `tfstate` container, short-lived OIDC tokens, blob versioning and 7-day soft delete with permanent deletion disallowed, `CanNotDelete` lock | The state contains secrets or data that must not be publicly reachable, a client, an auditor or the CSSF requires network isolation, or a self-hosted runner exists inside the network for other reasons |
| Permanent Owner role, no PIM (T9) | Section 1 | Passwordless sign-in with a passkey; ADR-0013 alerts fire for any caller | Recommended for Lumina Pay: PIM, a separate admin account, a privileged access workstation |
| Single Owner account, no break-glass account | Section 3 | None | Recommended for Lumina Pay: a break-glass account stored offline |
| Layer 7 denial of service, no WAF (T10) | Section 1 | Azure DDoS infrastructure protection; availability test with its Sev1 alert | The application exposes business endpoints handling user input |
| Authentication strength not enforced by the tenant | Section 1 | Passwordless sign-in configured on the administrator account | Entra ID P1 is available (Conditional Access authentication strengths) |

## 7. Limitations

- Single environment: only the development environment is modelled;
  production would add real customer data, purge protection and restricted
  operator access to analyse.
- Single analyst: the model was produced by a single analyst, without
  independent peer review; threat modelling is normally a team exercise.
- Point in time: the model reflects the architecture as of 2026-11-15 and must
  be updated when a new trust boundary, a new identity or a new endpoint is
  added.
- Tests verify the configuration on selected cases, not the provider
  mechanisms (section 1, assumptions).
- Scenarios S1 and S2 use a twin identity (`app-lp-tc-l8-twin`) to simulate a
  stolen CI token; their results apply to the real CI identity only as far as
  the equivalence of their role assignments is proven.

## References

- [Microsoft Learn — Penetration testing](https://learn.microsoft.com/en-us/azure/security/fundamentals/pen-testing)
- [MSRC — Penetration testing rules of engagement](https://microsoft.com/en-us/msrc/pentest-rules-of-engagement)
- [Microsoft Learn — Azure DDoS Protection FAQ](https://learn.microsoft.com/azure/ddos-protection/ddos-faq)
- [Microsoft Learn — Mandatory multifactor authentication for Azure](https://learn.microsoft.com/en-us/entra/identity/authentication/concept-mandatory-multifactor-authentication)