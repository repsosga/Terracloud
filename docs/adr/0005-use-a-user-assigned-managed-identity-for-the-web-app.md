# Use a user-assigned managed identity for the Web App

- Status: accepted
- Date: 2026-09-24

## Context and problem statement

The TerraCloud Web App must pull its container image from a private Azure Container Registry and resolve Key Vault references in its application settings. Lumina Pay's access-control requirements, derived from DORA pillar 1, exclude any static credential: no password, client secret or registry admin account may be stored in the application configuration, the Terraform state or the CI/CD platform.

The development compute layer (App Service Plan and Web App) is ephemeral to respect the project budget. It is destroyed at the end of each working session and recreated by a manual workflow, which currently takes 2 minutes 21 seconds. The identity used by the Web App must therefore allow reliable access to the registry and the Key Vault immediately after each recreation.

The problem is to select the type of identity the Web App uses to authenticate to the Azure Container Registry and the Key Vault.

## Decision Drivers

**Eliminatory**

- No static credential stored in configuration, Terraform state or CI/CD

**Trade-off**

- Reliability of the first image pull after each recreation, given Azure RBAC propagation delays
- Least privilege and limitation of the blast radius
- Ability to restrict which principals the CI pipeline may grant roles to
- Coupling between the identity lifecycle and the application lifecycle
- Operational simplicity for a five-person IT team
- Explicit dependency ordering in Terraform

## Considered Options
- Registry admin account or service principal with a client secret
- System-assigned managed identity
- User-assigned managed identity dedicated to a single application
- User-assigned managed identity shared across several applications

## Decision outcome

Chosen option: a user-assigned managed identity dedicated to a single application.

The identity `id-lp-tc-d-gwc-001` is a durable resource that is not part of the ephemeral compute layer. It holds two role assignments, both with `principal_type = ServicePrincipal`:

- `AcrPull` at the scope of the container registry
- `Key Vault Secrets User` at the scope of the Key Vault

The Web App uses this identity both for image pulls and for Key Vault reference resolution (`key_vault_reference_identity_id`). The Web App declares an explicit dependency on both role assignments, because the identity's permissions are a hidden dependency that the Web App does not otherwise reference.

The registry admin account and service principal secrets were eliminated because they rely on static credentials.

A system-assigned identity was rejected because it is created together with the Web App. Its role assignments can only be created afterwards, which introduces a race between RBAC propagation and the first image pull at every recreation of the ephemeral compute layer.

A shared user-assigned identity was rejected because it would accumulate the permissions of every application using it and enlarge the blast radius of a compromise.

## Consequences

**Positive**

- Role assignments already exist and are propagated when the Web App is recreated, removing the recurring race with the first image pull
- The identity lifecycle is decoupled from the application lifecycle, consistent with the ephemeral compute model
- The identity has a stable principal ID, which makes it possible to restrict the CI pipeline's delegated role assignments to this specific principal
- No credential exists that could expire, leak or require rotation

**Negative**

The identity and its permissions persist between sessions while no application uses it, creating a standing privilege without a consumer
Any principal holding Microsoft.ManagedIdentity/userAssignedIdentities/assign/action on the development resource group can attach the identity to another resource and inherit its access to the Key Vault. This currently includes the CI pipeline, and therefore any pull request through the `pull_request` federated credential
The explicit dependency guarantees that role assignments are created before the Web App, not that they are propagated; the very first deployment can still be affected by the propagation delay
The identity is an additional resource whose cleanup must be managed explicitly

**Important limit**

The identity type is not the decisive control against a malicious pull request. With the current ABAC condition, which allows `AcrPull` and `Key Vault Secrets User` assignments to any service principal, a system-assigned identity would not have prevented the pipeline from granting Key Vault access to a newly created resource. The root cause is that pull request runs obtain the full privileges of the CI identity.

## More Information

- Follow-up actions:
    -   - Replace the `pull_request` federated credential with a dedicated read-only plan identity. The identity has read-only access to the state blob, and pull request plans run with `-lock=false`, because write access would allow an unreviewed pull request to tamper with the state used by the next trusted apply. Implemented before L3.
    - Restrict the ABAC condition on the CI role assignment to the principal ID of id-lp-tc-d-gwc-001.
    - Create an Activity Log alert on managed identity assignments to new resources (L6).
    - Use this identity as the basis of the first purple team scenario, "abuse of a compromised managed identity" (L8).
- This decision should be revisited if additional applications are deployed; each application must receive its own dedicated identity.
- ADR-0003 defines the shared CI identity whose privileges are discussed above.
- ADR-0004 defines the naming convention used for the identity.