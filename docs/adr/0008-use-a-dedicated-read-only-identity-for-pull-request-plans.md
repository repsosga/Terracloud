# Use a dedicated read-only identity for pull request plans

- Status: accepted
- Date: 2026-10-07

## Context and problem statement

TerraCloud uses GitHub Actions with OIDC federation to Microsoft Entra ID; no client secret is stored. Until this decision, the CI identity `app-lp-tc-ci` held two federated credentials, one for runs on `main` and one for pull request runs. Both obtained the same privileges.

A pull request runs code that has not yet been reviewed: with the `pull_request` trigger, the workflow file and the Terraform configuration come from the pull request branch. ADR-0005 showed that a malicious pull request could therefore create resources, attach the user-assigned identity `id-lp-tc-d-gwc-001` to obtain Key Vault access, create role assignments allowed by the ABAC condition, or alter the Terraform state used by the next trusted apply on `main`. A single compromised GitHub account would be enough for a five-person team.

DORA pillar 1 requires least-privilege access control. The privileges of a pipeline run must follow the level of trust in the code it executes.

The problem is to decide which identity and which privileges pull request runs should use, while keeping a Terraform plan in each pull request for review.

## Decision Drivers

**Eliminatory**
- Unreviewed code must not be able to modify Azure resources, role assignments or the Terraform state

**Trade-off**
- Keeping a Terraform plan in each pull request to support review
- Least privilege and limitation of the blast radius
- Trust boundary enforced outside the files controlled by the pull request author
- Operational effort for a five-person IT team
- Consistency with the shared CI identity model of ADR-0003
- No additional cost

## Considered Options

- Keep a single CI identity for pull requests and `main`
- Remove Azure access from pull requests and run only `terraform fmt` and `terraform validate`
- Require a manual approval through a GitHub environment before pull request runs, keeping the full CI identity
- Dedicated read-only identity with write access to the state blob to acquire the state lock
- Dedicated read-only identity with read-only access to the state blob, and plans run with `-lock=false`

## Decision outcome

Chosen option: a dedicated read-only identity with read-only access to the state blob, and plans run with `-lock=false`.

The App Registration `app-lp-tc-ci-plan` holds the only `pull_request` federated credential, using GitHub's immutable subject format. `app-lp-tc-ci` keeps only the `main` credential and its existing privileges. The plan identity holds four role assignments:

- `Reader` on `rg-lp-tc-d-gwc-001`
- `TerraCloud Terraform Dev Plan Reader` on `rg-lp-tc-d-gwc-001`, limited to `Microsoft.Web/sites/config/list/Action`, required to read Web App settings during refresh
- `Storage Blob Data Reader` on the `tfstate` container
- `TerraCloud Terraform Policy Plan Reader` on the subscription, limited to reading policy definitions, policy assignments and the subscription

Both pull request workflows authenticate with `vars.AZURE_PLAN_CLIENT_ID` and run `terraform plan -lock=false -input=false`. Automatic resource provider registration is disabled in both Terraform configurations (`skip_provider_registration = true`), because it would require a subscription-level write permission; resource providers are registered once by an administrator.

Keeping a single identity was eliminated because it gives unreviewed code the full privileges of the pipeline.

Removing Azure access from pull requests was rejected because the plan is the main review artefact of an infrastructure change.

A manual approval before pull request runs was rejected because the approver would authorise unreviewed code to run with full privileges, and the friction would apply to every pull request.

Write access to the state blob was rejected because acquiring a lease requires write permission, which also allows overwriting or deleting the state. An unreviewed pull request could then influence the actions of the next trusted apply. A plan never writes the state, so the lock provides no protection during a plan.

## Consequences

**Positive**

- A pull request can no longer modify resources, role assignments or the state, even with a valid token
- The trust boundary is enforced by Entra ID: a pull request token carries the `pull_request` subject, which `app-lp-tc-ci` no longer accepts, whatever the workflow file contains
- Both controls were verified by negative tests: a write attempt with the plan identity failed with `AuthorizationFailed`, and a pull request using the main client ID was rejected with `AADSTS700213`
- Pull requests keep a Terraform plan for review
- No additional cost

**Negative**

- A second identity and two additional custom roles must be maintained out of band in `bootstrap/`
- New resource types may require additional list actions for the plan identity; each one must be added explicitly, without wildcards
- The plan identity can read the full state and the Web App settings; this remains acceptable only as long as no secret is stored in the state or in app settings
- A plan run without the lock may show a stale result if an apply runs at the same time; it has no effect on the infrastructure because a pull request plan is never applied
- Resource providers must be registered manually before a new service is used
- Runs on `main` still hold full privileges: protection of the `main` branch becomes the main control against unreviewed changes

## More Information

- Follow-up actions:
  - Protect the apply and destroy workflows with a GitHub environment requiring an approval.
  - Migrate the main workflows from `secrets.AZURE_CLIENT_ID` to a repository variable, for consistency with `vars.AZURE_PLAN_CLIENT_ID`.
  - Apply the same separation to the production identity if a production environment is deployed.
- This decision should be revisited if pull requests from forks are accepted, if a production environment is deployed, or if a secret ever needs to be stored in the state.
- ADR-0003 remains valid: identities are still shared across environments; this decision separates them by trust level, not by environment.
- ADR-0005 identified the risk and lists this decision as a follow-up action.