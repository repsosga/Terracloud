# Documentation index

Back to the [project README](../README.md). Scripts are indexed in [`scripts/README.md`](../scripts/README.md).

## Architecture decision records

| # | Decision | Status |
|---|---|---|
| [0001](adr/0001-select-primary-azure-region.md) | Select the primary Azure region for TerraCloud | accepted |
| [0002](adr/0002-use-a-single-azure-subscription-for-terracloud.md) | Use a single Azure subscription for Lumina Pay | accepted |
| [0003](adr/0003-isolate-development-and-production-within-a-single-azure-subscription.md) | Isolate development and production environments within a single Azure subscription | accepted |
| [0004](adr/0004-define-azure-naming-and-tagging-conventions.md) | Define Azure naming and tagging conventions | accepted |
| [0005](adr/0005-use-a-user-assigned-managed-identity-for-the-web-app.md) | Use a user-assigned managed identity for the Web App | accepted |
| [0006](adr/0006-manage-the-deployed-image-version-through-a-versioned-tfvars-file.md) | Manage the deployed image version through a versioned tfvars file | accepted |
| [0007](adr/0007-accept-public-network-access-for-the-container-registry.md) | Accept public network access for the container registry | accepted |
| [0008](adr/0008-use-a-dedicated-read-only-identity-for-pull-request-plans.md) | Use a dedicated read-only identity for pull request plans | accepted |
| [0009](adr/0009-use-a-temporary-ip-restricted-opening-for-administrator-access-to-the-private-key-vault.md) | Use a temporary, IP-restricted opening for administrator access to the private Key Vault | accepted |
| [0010](adr/0010-deny-network-access-to-the-kudu-scm-site-by-default.md) | Deny network access to the Kudu SCM site by default | accepted |
| [0011](adr/0011-accept-public-network-access-for-the-terraform-state-storage-account.md) | Accept public network access for the Terraform state storage account | accepted |
| [0012](adr/0012-collect-key-vault-audit-logs-in-a-durable-log-analytics-workspace.md) | Collect Key Vault audit logs in a durable Log Analytics workspace | accepted |
| [0013](adr/0013-alert-on-security-relevant-operations-with-activity-log-alerts.md) | Alert on security-relevant control-plane operations with Activity Log alerts | accepted |
| [0014](adr/0014-observe-the-paas-workload-with-application-insights-and-an-ephemeral-availability-test.md) | Observe the PaaS workload with Application Insights and an ephemeral availability test | accepted |

## Runbooks

- [Incident response and notification](runbooks/incident-notification.md): how an incident is classified and when it is reported under DORA and the GDPR.
- [Create or update a Key Vault secret](runbooks/key-vault-secrets.md): writing a secret into the private Key Vault.
- [L8 purple team execution](runbooks/l8-purple-team-execution.md): step-by-step execution of the purple team exercise, from pre-flight checks to teardown verification.

## Security

- [Threat model](security/threat-model.md): STRIDE analysis of the development environment, per trust boundary.
- [Rules of engagement](security/rules-of-engagement.md): authorisation, scope and prohibitions of the L8 purple team exercise.
- [Purple team report](security/purple-team-report.md): scenarios, findings, detection coverage and remediation of the L8 exercise.
- [History scan report](security/history-scan-report.md): what the Git history would publish (secrets, identifiers, personal data), the options and the decision before publication.
- [Vulnerability exception process](security/vulnerability-exceptions/README.MD): how a CRITICAL vulnerability found by Trivy may be temporarily accepted.
- [Vulnerability exception template](security/vulnerability-exceptions/VULN-EXC-XXX.md): the form used to record an exception.
- [Encryption of data at rest and in transit](security/vulnerability-exceptions/encryption.md): how each resource that holds data is encrypted at rest and in transit, and the evidence behind each statement.

## Exit strategy and third-party risk (DORA pillar 4)

- [Dependency map](exit-strategy/dependency-map.md): every service the platform needs to run and to be rebuilt, with its criticality, lock-in and rebuild order.
- [Portability assessment](exit-strategy/portability-assessment.md): the equivalent of each dependency elsewhere and the effort to move it (draft).
- [Data export](exit-strategy/data-export.md): the real export of images, states, logs and secrets, how completeness was proven and how to restore it.
- [M5 rebuild report](exit-strategy/m5-rebuild-report.md): the timed rebuild after the loss of the dev resource group, with its RTOs and findings.
- [Exit strategy](exit-strategy/exit-strategy.md): triggers, planned and stressed exit plans, testing and limits.
- [Concentration risk assessment](exit-strategy/concentration-risk.md): zone, region and provider-group concentration, and the recovery region.
- [Register of information](exit-strategy/register-of-information.md): the DORA Article 28(3) register for the fictional entity, with its gaps (proposed).

## Other documents

- [Service level objective](slo.md): the availability objective of the platform and how it is measured.
- [Backlog](backlog.md): out-of-scope findings captured during the work, waiting for their turn.
