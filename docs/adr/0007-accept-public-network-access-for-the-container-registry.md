# Accept public network access for the container registry
 
- Status: accepted
- Date: 2026-10-05
## Context and problem statement
 
The TerraCloud roadmap initially required private endpoints for both the Azure Container Registry and the Key Vault (L3 MUST). Milestone M1 requires the application to be reachable without public exposure of data or secrets.
 
The container registry `lptcdgwc001de4d93ee` uses the Basic tier. Private endpoints and network access restrictions on Azure Container Registry are only available on the Premium tier. Images are pushed by GitHub-hosted runners, which reach Azure over the Internet: a registry without public network access would also require a self-hosted runner deployed inside the virtual network.
 
The registry stores container images only. These images are scanned by Trivy before being pushed and contain no secrets, no customer data and no personal data. Secrets are stored exclusively in the Key Vault (ADR-0005).
 
Lumina Pay operates with a five-person IT team and a constrained infrastructure budget. DORA applies a proportionality principle: ICT risk management measures must be proportionate to the size and risk profile of the entity.
 
The problem is to decide whether the container registry must be isolated from the public network, or whether its public endpoint can be accepted with compensating controls.
 
## Decision Drivers
 
**Eliminatory**
- No public exposure of data or secrets (milestone M1)
**Trade-off**
- Reduction of the attack surface reachable from the Internet
- Infrastructure cost
- Compatibility with GitHub-hosted CI runners
- Operational effort for a five-person IT team
- Proportionality to the sensitivity of the stored content
- Alignment with Microsoft network security recommendations
## Considered Options
 
- Basic tier with public network access and compensating identity controls
- Premium tier with a private endpoint, public access disabled and a self-hosted CI runner in the virtual network
- Premium tier with public access restricted to an IP allowlist
## Decision outcome
 
Chosen option: Basic tier with public network access and compensating identity controls.
 
The registry does not store data or secrets, so its public endpoint does not violate milestone M1. The registry's protection relies on identity rather than on network isolation:
 
- Authentication exclusively through Microsoft Entra ID
- Admin account disabled and anonymous pull not enabled
- Least-privilege RBAC: `AcrPush` for the CI identity through OIDC, `AcrPull` for the Web App user-assigned identity
- No long-lived credential: CI tokens are short-lived and issued per workflow run
- Images scanned by Trivy before push, with a blocking gate on CRITICAL vulnerabilities
The Premium tier with a private endpoint was rejected as disproportionate. It costs ten times the Basic tier (approximately 50 USD per month instead of 5 USD per month), which alone would consume half of the project's total budget in a single month. It would also require deploying, patching and securing a self-hosted CI runner inside the virtual network. For a team without a dedicated system administrator, this runner would become a new privileged asset to operate, with a risk potentially higher than the one it mitigates.
 
The IP allowlist option was rejected because it also requires the Premium tier, and GitHub-hosted runners use large and frequently changing IP ranges that cannot be reliably allowlisted.
 
## Consequences
 
**Positive**
 
- No additional infrastructure cost
- GitHub-hosted runners continue to push images without a self-hosted runner
- No new privileged asset to operate
- The decision is consistent with the sensitivity of the stored content and with the DORA proportionality principle
**Negative**
 
- The registry endpoint remains reachable and enumerable from the Internet
- A stolen `AcrPush` token can be used from any location to push a malicious image; protection relies entirely on identity controls
- The decision deviates from the Microsoft cloud security benchmark recommendation to secure PaaS services with private network access, and from the initial L3 MUST of the roadmap
- If images ever contained sensitive data or secrets, this decision would no longer satisfy milestone M1
## More Information
 
- The L3 roadmap item "private endpoints for the ACR and the Key Vault" is narrowed to the Key Vault only.
- A time-boxed demonstration of the Premium tier with a private endpoint was considered and abandoned to preserve the project schedule. It is documented in the "limits and out of scope" section of the project documentation.
- Residual risk mitigations:
  - Send registry login and repository events to Log Analytics and alert on unexpected push activity (L6).
  - Make deployed images immutable through tag locking or digest pinning (ADR-0006).
  - Restrict pull request runs to a read-only identity so that they cannot push images (ADR-0005).
- This decision must be revisited if:
  - images become sensitive or contain data that must not be publicly reachable;
  - a client, an auditor or the CSSF requires network isolation of the registry;
  - a self-hosted runner inside the network exists for other reasons, removing the main operational cost of the private option.
- Prices retrieved from the Azure Retail Prices API on 2026-10-05, in USD, for Germany West Central (registry unit, excluding storage):
  | Tier | USD/day | USD/month (30 days) |
  |------|--------:|--------------------:|
  | Basic | 0.1666 | 5.00 |
  | Standard | 0.6666 | 20.00 |
  | Premium | 1.6666 | 50.00 |
  The Standard tier does not support private endpoints and was therefore not a candidate. The private option would also add the cost of the private endpoint itself and of the self-hosted runner, which are not included above.