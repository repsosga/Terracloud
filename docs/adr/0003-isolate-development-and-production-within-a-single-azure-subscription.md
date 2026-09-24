# Isolate development and production environments within a single Azure subscription

- Status: accepted
- Date: 2026-09-24

## Context and problem statement

ADR-0002 stated that Lumina Pay will use a single subscription for both production and development environments. Since both environments share the same subscription, the company must define how they are isolated from each other to mitigate accidental changes, overly broad permissions and the potential blast radius of a misconfiguration or compromised identity. The isolation model must provide clear boundaries between development and production while remaining simple enough to operate for an IT team of five members.

## Decision Drivers

**Eliminatory**
- None identified

**Trade-off**
- Isolation between development and production environments
- Least-privilege access control
- Reduction of the potential blast radius
- Separation of Terraform states between environments
- Controlled CI/CD access to each environment
- Operational simplicity
- Proportionality to the size of the IT team

## Considered Options

- Separate development and production using dedicated resource groups only
- Separate environments using dedicated resource groups, Terraform states, and a shared CI identity
- Separate environments using dedicated resource groups, Terraform states, and distinct CI identities

## Decision outcome

Chosen option: separate development and production using dedicated resource groups, separate Terraform states, and a shared CI identity.

Development and production resources will be deployed into distinct resource groups and managed through separate Terraform states. This reduces the risk of accidental cross-environment changes and provides clear operational boundaries while keeping the deployment model simple.

A single CI identity will be shared across both environments to avoid unnecessary identity-management complexity for a five-person IT team. Its permissions must remain scoped according to the principle of least privilege.

Using distinct CI identities would provide stronger isolation and reduce the blast radius of a compromised pipeline identity, but the additional operational overhead is not considered proportionate to Lumina Pay's current size and requirements.

## Consequences

**Positive**

- Clear separation between development and production resources through dedicated resource groups
- Reduced risk of accidental cross-environment changes through separate Terraform states
- Simpler CI identity management by reusing a single Azure identity
- Lower operational overhead for a five-person IT team
- RBAC permissions can still be scoped to the required resource groups and resources

**Negative**

- The shared CI identity increases the potential blast radius if it is compromised
- Misconfigured RBAC assignments could grant broader access across both environments
- The isolation is weaker than with distinct CI identities for development and production
- Additional care is required in CI/CD workflows to ensure that the correct environment and Terraform state are targeted

## More Information

- This decision should be revisited if Lumina Pay requires stronger isolation between development and production environments.
- Separate CI identities should be considered if production access becomes more restricted, the number of operators increases, or the impact of a compromised shared CI identity becomes unacceptable.
- Development and production must continue to use separate Terraform states and dedicated resource groups.
- CI/CD workflows must explicitly target the intended environment to reduce the risk of accidental cross-environment deployment.
- This ADR depends on ADR-002, which defines the use of a single Azure subscription for both environments.