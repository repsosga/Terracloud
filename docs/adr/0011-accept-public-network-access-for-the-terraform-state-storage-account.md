# Accept public network access for the Terraform state storage account

- Status: accepted
- Date: 2026-10-21
- Last reviewed: 2026-11-15

## Context and problem statement

The Terraform state of TerraCloud is stored in the storage account `lptcstategwc001863c6d` (resource group `rg-lp-tc-state-gwc-001`). It is read and written by the CI pipeline at every run, and occasionally by an administrator running `terraform plan` from a workstation.

The state is not only a file that could leak. It contains values marked `sensitive`, such as the Web App `site_credential` and `custom_domain_verification_id`; Terraform masks them in the output but stores them in clear text in the state. More importantly, the state is what Terraform considers to be the truth about the infrastructure. A principal able to write to it can make the pipeline perform destructive actions without touching Azure directly:

- removing a resource from the state blocks the next apply and leaves the real resource unmanaged, so that changes made to it are no longer detected;
- adding an entry that points to a real resource absent from the code makes the next apply destroy that resource;
- changing a resource ID makes Terraform manage, and reconfigure, another resource.

The pipeline runs on GitHub-hosted runners, which reach Azure over the Internet. The storage account currently has `publicNetworkAccess = Enabled`.

During L3, the Key Vault was closed to the public network (ADR-0009), while the container registry kept its public endpoint with compensating identity controls (ADR-0007). DORA pillar 1 requires access control and protection of ICT assets, proportionate to the size and risk profile of the entity.

The problem is to decide whether the state storage account must be isolated from the public network, or whether its public endpoint can be accepted with compensating controls.

## Decision Drivers

**Eliminatory**
- The CI pipeline, running on GitHub-hosted runners, must be able to read and write the state
- No static credential may be used to access the state

**Trade-off**
- Reduction of the attack surface reachable from the Internet
- Integrity and recoverability of the state
- Confidentiality of the values stored in the state
- Infrastructure cost
- Operational effort for a five-person IT team without a dedicated system administrator
- Ability for an administrator to run `terraform plan` from a workstation
- Consistency with ADR-0007

## Considered Options

- Public network access with identity-based controls, account keys disabled and versioning
- Private endpoint for the blob service, public network access disabled and a self-hosted CI runner inside the virtual network
- Public network access restricted to an IP allowlist

## Decision outcome

Chosen option: public network access with identity-based controls, account keys disabled and versioning.

Access to the state relies on identity rather than on network isolation:

- Shared key access disabled (`allowSharedKeyAccess = false`): only a Microsoft Entra ID token grants access to the data, and every access is attributable to an identity
- Anonymous blob access disabled (`allowBlobPublicAccess = false`)
- HTTPS only, with TLS 1.2 minimum
- Short-lived OIDC tokens for the CI, with the apply identity restricted to the `main` branch and a read-only identity for pull requests (ADR-0008)
- Data-plane roles scoped to the `tfstate` container, not to the storage account: `Storage Blob Data Contributor` for the CI apply identity and the administrator account, `Storage Blob Data Reader` for the pull request plan identity

Because the main risk of a state is its integrity, the state is recoverable:

- Blob versioning enabled
- Blob soft delete and container soft delete, 7 days, with permanent deletion not allowed

A private endpoint with a self-hosted runner was rejected as disproportionate. The private endpoint would be durable, since the state is used at every run, at about 0.01 USD per hour, or roughly 7 USD per month. The self-hosted runner would be a virtual machine to deploy, patch and secure: at the B2s_v2 price recorded in ADR-0001 (0.096 USD per hour), it would cost about 70 USD per month if left running, close to the total project budget. For a team without a dedicated system administrator, this runner would become a new privileged asset, holding the pipeline's permissions, with a risk potentially higher than the one it mitigates. Closing the account would also prevent an administrator from running `terraform plan` from a workstation.

The IP allowlist option was rejected because GitHub-hosted runners use large and frequently changing IP ranges that cannot be reliably allowlisted. Allowing them all would provide little protection.

## Consequences

**Positive**

- No additional infrastructure cost
- GitHub-hosted runners and administrator workstations keep access to the state without a self-hosted runner
- No new privileged asset to operate
- Without account keys, an unauthenticated attacker on the Internet cannot read or write the state
- A tampered or deleted state can be restored from a previous version
- The decision is consistent with ADR-0007 and with the DORA proportionality principle

**Negative**

- The storage endpoint remains reachable and enumerable from the Internet
- A stolen token of a principal with write access on the state can be used from any location to read or tamper with the state; protection relies entirely on identity controls
- Tampering with the state can lead to a destructive apply performed by the pipeline with its own permissions; ~~the review of the plan before apply is currently the main safeguard~~ (corrected on 2026-11-15, see More Information)
- Values marked `sensitive`, including `site_credential`, are stored in clear text and exposed to any principal able to read the state
- The administrator account holds standing write access to the state, needed to acquire the state lock when running `terraform plan` from a workstation; unlike the Key Vault (ADR-0009), this data-plane access is not granted just in time
- Writes and deletions on the state are not yet sent to Log Analytics, so tampering would leave no trace that is reviewed
- Recovery depends on detecting the tampering within the 7-day soft delete window for deleted versions
- Infrastructure encryption (double encryption) is not enabled and can only be enabled when creating a storage account
- The decision deviates from the Microsoft cloud security benchmark recommendation to secure PaaS services with private network access

## More Information

- Configuration verified on 2026-10-21:

  | Property | Value |
  |---|---|
  | `encryption.keySource` | `Microsoft.Storage` (AES-256, Microsoft-managed keys) |
  | `encryption.requireInfrastructureEncryption` | `false` |
  | `minimumTlsVersion` | `TLS1_2` |
  | `enableHttpsTrafficOnly` | `true` |
  | `allowSharedKeyAccess` | `false` |
  | `allowBlobPublicAccess` | `false` |
  | `publicNetworkAccess` | `Enabled` |
  | Blob versioning | `true` |
  | Blob soft delete | `true`, 7 days, `allowPermanentDelete = false` |
  | Container soft delete | `true`, 7 days |

- Encryption at rest protects the state against access to the physical storage layer, not against an authenticated principal: the storage service decrypts the data for any authorized request. Confidentiality and integrity of the state therefore rely on access control.
- Data-plane role assignments verified on 2026-10-21: three assignments, all scoped to the `tfstate` container (two `Storage Blob Data Contributor`, one `Storage Blob Data Reader`). No assignment exists at the storage account scope.
- Follow-up actions:
  - Send storage diagnostic logs for blob writes and deletions to Log Analytics, and alert on writes to the state outside pipeline runs (L6). (Open, in backlog.)
  - Apply a `CanNotDelete` resource lock to the state storage account: versioning protects the content, not the account itself. (Done: `CanNotDelete` lock on the resource group `rg-lp-tc-state-gwc-001`, verified on 2026-11-15.)
  - Reduce the delete permissions of the CI apply identity on durable resources, so that a tampered state cannot make the pipeline destroy them (roadmap L4 technical note). (Open, tested in scenario S2.)
- Review of 2026-11-15 (threat model, T3):
  - The plan is not reviewed before apply: `terraform-dev-main.yml` runs `terraform plan` and `terraform apply -auto-approve tfplan` in the same job, with no approval gate. No preventive control currently prevents a tampered state from making the pipeline delete a resource, and writes to the state are not yet logged.
  - The decision itself is unchanged: public network access is unrelated to the plan review.
  - The follow-up action on the CI delete permissions on durable resources becomes the main remediation; it is tested in scenario S2.
  - `prevent_destroy` would not mitigate this threat, because the targeted resource is absent from the code.
- This decision must be revisited if:
  - the state starts containing secrets or data that must not be reachable from the public network;
  - a client, an auditor or the CSSF requires network isolation of the state;
  - a self-hosted runner inside the network exists for other reasons, removing the main operational cost of the private option.
- Private endpoint price taken from the L3 measurement of 2026-10-10 (Standard Private Endpoint, 0.01 USD per hour); VM price taken from ADR-0001.
- ADR-0007 applies the same reasoning to the container registry.
- ADR-0008 defines the read-only identity used for pull requests.
- ADR-0009 explains why the Key Vault, which stores secrets, is closed to the public network instead.
- The threat model (`docs/security/threat-model.md`, threat T3) documents the state tampering scenario.