# Backlog

Out-of-scope findings captured during ongoing work. An item lands here instead
of being handled on the spot, and is picked up only once the current objective
is closed.

## IAM and RBAC

- [ ] Check the ABAC condition on the CI's `TerraCloud Terraform Dev Resource Manager`
      assignment: the role holds `roleAssignments/write` and `roleAssignments/delete`
      on the dev resource group, which is a privilege escalation path without a condition.
- [ ] Manage role definitions in Terraform (`azurerm_role_definition`): a role
      definition managed outside Terraform eventually drifts.
- [ ] F8: `TerraCloud Terraform RG Manager` and `TerraCloud Terraform Policy Manager`
      are assigned at subscription scope.
- [ ] Remove the legacy name-based federated identity credentials; add an immutable
      `:pull_request` federated credential on the read app (`app-lp-tc-ci-plan`).
- [ ] Move the web app identity into `bootstrap/` (L9, `removed` / `import` blocks).

## CI/CD

- [ ] Add `concurrency` groups to every workflow that touches the dev state.
- [ ] F4 decision: return to the saved plan? Root cause understood: a saved plan
      embeds the backend configuration (the plan job's `-backend-config`, i.e. OIDC
      as the read app). Fix: init the plan job with `use_azuread_auth=true` only.
- [ ] Align the local Terraform CLI version with the CI version and tighten
      `required_version` (currently `>= 1.6`) in every root.
- [ ] Align `terraform-destroy-dev.yml` with the apply job: reuse the `azure/login`
      session and init the backend with `use_azuread_auth=true` only (one auth
      mechanism per job).

## Governance

- [ ] Harden the F6 policy against reuse of the web app name during the FinOps
      teardown window.
- [ ] F6 policy does not cover deployment slots (`Microsoft.Web/sites/slots`), which
      can also carry a user-assigned identity.

## Documentation

- [ ] ADR "Federated credentials with immutable OIDC subjects".
- [ ] ADR "Plan/apply identity split with saved plans".
- [ ] **Before publication (L10): documents cite scripts that are not in the repository.**
      Fix each reference (point to the real script, or state that the script was not kept):
      - `docs/adr/0010-deny-network-access-to-the-kudu-scm-site-by-default.md`, line 94: `scripts/kudu-admin-session.sh`
      - `docs/adr/0013-alert-on-security-relevant-operations-with-activity-log-alerts.md`, line 129:
        `scripts/alerts/apply-security-alerts.sh` and `scripts/alerts/t6-detection-test.sh`
        (the scripts in the repository are `scripts/security-alerts.sh` and `scripts/t6-detection-test.sh`)
      - `docs/security/purple-team-report.md`, line 17: `scripts/alerts/`; line 653:
        `scripts/f6/delete-old-governance-state.sh`; line 654: `scripts/alerts/apply-security-alerts.sh`;
        line 658: `scripts/alerts/t6-detection-test.sh`

## Existing L8 backlog

- [ ] Tooling for F1 and F10.
- [ ] Alerts for F2, F7 and F11.
- [ ] Key Vault diagnostic settings and purge protection.
- [ ] Rules of Engagement lifecycle.
- [ ] Notion.

## Later phases

- [ ] L9: RTO and rebuild.
- [ ] L10: gitleaks, masked IDs, GitHub history, public repository.
- [ ] GitHub environment `AZURE` is referenced by no workflow and by no federated credential: confirm it is stale, then delete it.
- [ ] Image provenance: the CI identity can push images (AcrPush) and deploy them into the
      sanctioned web app, which runs with id-lp-tc-d-gwc-001. Assess, then pin images by
      digest and verify signatures (identified while drafting report v1.3, not rated).
- [ ] actions/checkout@v4 targets Node.js 20, now forced to Node.js 24 on GitHub runners:
      upgrade the action in every workflow.
- [ ] Guard layer: alert-lp-tc-d-gwc-guard-ag-001 and alert-lp-tc-d-gwc-guard-alert-001 watch
      only `write` on action groups and alert rules in the dev resource group, not `delete`;
      no rule watches the guard action group itself; the guard layer is not in Terraform.
- [ ] The bootstrap/ state is in container `tfstate`, which the infrastructure CI identity can
      write (S2 pattern against administrator applies): move it to a dedicated container.
- **No rule watches lock creation or change** (found 2026-12-16, L9 detection measurement). `Microsoft.Authorization/locks/write` is covered by no Activity Log alert: a lock deletion is alerted, but its replacement, or a new `ReadOnly` lock that would block deployments, is not. Not rated.

Zone redundancy of the App Service plan (finding Z1). The plan runs one instance and the code requests no zone redundancy: the loss of one zone can stop the payment service. Production requirement: zone_balancing_enabled = true and at least two instances (doubles the plan's cost). Source: docs/exit-strategy/concentration-risk.md, section 3.
Make the region a single input. environments/dev/resource-group.tf holds a literal location that bypasses var.location; the governance root and the bootstrap scripts hold their own. Source: concentration risk assessment, section 4.4.
Region-independent resource names. The region code gwc is in the names of 37 files, backends included, and the storage account, registry and vault names are global: a rebuild in France Central needs new names everywhere. Source: section 4.4.
State recovery for a rebuild in another region. Decide between restoring the exported states and importing the surviving subscription-level resources into empty states; test it. Source: section 4.4, item 4.
Prove the recovery region with a deployment. The read-only check met the necessary conditions in France Central; capacity and quota are only proven by deploying (short-lived, then destroyed). Source: section 4.3.
Record the recovery region decision as an ADR (France Central; Germany North rejected). Source: section 4.3.
No policy enforces EU data residency. The only location rule, `Allowed Locations` (assigned at subscription scope), allows only `germanywestcentral` with the effect `audit`: it reports a deployment outside that region, inside or outside the EU, as non-compliant, but prevents none, and it would also report a rebuild in France Central. Found by scripts/l9/concentration-facts.sh (rerun on 2026-12-19; the 2026-12-17 run had missed the rule), outside the scope of the assessment; source: section 2 and section 4.4, item 6.- **Allowed Locations reports the global resources as non-compliant.** The rule allows `germanywestcentral` only, and the 19 resources whose location is `global` (alert rules, action groups) are reported NonCompliant: false positives that hide real ones. Fix: add `global` to the allowed values. Seen on 2026-12-19 in the compliance state, outside the sealed evidence.
