# Define Azure naming and tagging conventions

- Status: accepted
- Date: 2026-09-24

## Context and problem statement

Lumina Pay must define consistent naming and tagging conventions for its Azure resources. As the platform grows across development and production environments, inconsistent resource names and metadata could make resources harder to identify, govern, automate, and attribute to the appropriate workload or environment.
The conventions must provide enough information to support operations, cost management, security and compliance activities while remaining simple and compatible with Azure resource-specific naming constraints.

## Decision Drivers

**Eliminatory**
- Compatibility with Azure resource-specific naming constraints

**Trade-off**
- Consistency across resources and environments
- Ease of resource identification
- Support for governance and policy enforcement
- Support for cost allocation and ownership tracking
- Support for security and compliance classification
- Simplicity and readability
- Compatibility with automation and Terraform

## Considered Options

- Use Azure default resource names with minimal tagging
- Use a standardized naming convention with mandatory governance tags
- Use a standardized naming convention with mandatory governance tags and documented exceptions for Azure resource-specific constraints

## Decision outcome

Chosen option: use a standardized naming convention with mandatory governance tags and documented exceptions for Azure resource-specific constraints.

Azure resources will follow the naming pattern:

`<type>-<org>-<workload>-<env>-<region>-<instance>`

For Lumina Pay, the standard abbreviations are:

- `org`: `lp`
- `workload`: `tc`
- `env`: `d` for development and `p` for production
- `region`: `gwc` for Germany West Central
- `instance`: sequential three-digit identifier such as `001`

The convention will be adapted when Azure resource-specific naming constraints prevent the standard format from being applied directly. Such exceptions must remain deterministic and documented.

The following tags are mandatory where supported:

- `owner`
- `environment`
- `workload`
- `data-classification`
- `compliance-dora`
- `compliance-rgpd`

The `expires-on` tag is conditional and must be used for temporary or ephemeral non-production resources when a known destruction date exists, using the `YYYY-MM-DD` format.

## Consequences

**Positive**

- Consistent and predictable resource naming across environments
- Easier identification of resource ownership, workload, environment and region
- Improved support for governance, cost tracking and automation
- Tags provide additional metadata for security, compliance and lifecycle management
- Deterministic naming improves compatibility with Terraform and CI/CD automation
- Documented exceptions allow the convention to remain usable across Azure services with different naming constraints

**Negative**

- The standard naming pattern cannot be applied identically to every Azure resource type
- Exceptions increase documentation and maintenance effort
- Incorrect or missing tags may reduce the effectiveness of governance and cost allocation
- Changes to naming conventions can be difficult to apply after resources have already been deployed
- Additional validation may be required in Terraform or Azure Policy to enforce the convention consistently

## More Information

- This decision should be revisited if Azure resource naming constraints or organizational requirements make the current convention difficult to apply consistently.
- Any exception to the standard naming pattern must be documented and remain deterministic.
- The `expires-on` tag is required only for temporary or ephemeral non-production resources when a known destruction date exists.
- Azure Policy may later be used to enforce mandatory tags and selected governance rules derived from this convention..
- Naming and tagging rules implemented in Terraform must remain aligned with this ADR.
- ADR-001 defines the target Azure region used by the `region` component of the naming convention.
- Function component (added 2026-10-08): resources that exist several times with different roles in the same scope (subnets, network security groups, private endpoints) include a function code before the instance: `<type>-<org>-<workload>-<env>-<region>-<function>-<instance>`. Function codes: `appint` (App Service VNet integration), `pep` (private endpoints); for a private endpoint, the function code is the target resource type (for example `kv`).