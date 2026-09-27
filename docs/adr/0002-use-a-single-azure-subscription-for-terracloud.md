# Use a single Azure subscription for Lumina Pay

- Status: accepted
- Date: 2026-09-23

## Context and problem statement

Lumina Pay must define how its Azure workloads are organized across subscriptions. The subscription model affects governance, access control, cost management, policy assignment, and the isolation between development and production environments. As the IT team only has five members, the decision is whether to use a single subscription or separate subscriptions for each environment. In either case, the chosen model must provide an appropriate level of governance and isolation while remaining proportionate to the team's size and operational capacity.

## Decision Drivers

**Eliminatory**
- None identified

**Trade-off**
- Isolation between development and production environments
- Separation of RBAC scopes
- Ability to apply governance and policies per environment
- Cost management simplicity
- Administrative complexity
- Proportionality to the size of the IT team

## Considered Options

- Single Azure subscription for development and production
- Separate Azure subscriptions for development and production

## Decision outcome

Chosen option: use a single Azure subscription for development and production.

For an IT team of five members, maintaining separate subscriptions for each environment would add operational and administrative complexity that is not justified by the current scope. Separation through dedicated resource groups, combined with least-privilege RBAC assignments and Azure Policies, provides an appropriate level of governance and isolation for Lumina Pay.

A second subscription would strengthen isolation and provide clearer policy and access-control boundaries, but these additional benefits are not proportionate to the current size of the team and the project requirements.

## Consequences

**Positive**

- Simpler administration and governance
- Simpler cost tracking and budget management
- Proportionate to the size and operational capacity of the five-person IT team
- Fewer subscription-level RBAC, policy, budget and pipeline configurations to maintain

**Negative**

- Weaker isolation between development and production environments
- Larger potential blast radius in case of overly broad RBAC assignments or policy misconfiguration
- Less separation of subscription-level governance, policies, budgets and quotas between environments

## More Information

- This decision should be revisited if Lumina Pay requires stronger isolation between development and production environments.
- A move to separate subscriptions may become appropriate if the team grows, production access must be restricted to a smaller group, or different subscription-level policies and budgets are required.
- ADR-003 defines how development and production are isolated within the selected single-subscription model.