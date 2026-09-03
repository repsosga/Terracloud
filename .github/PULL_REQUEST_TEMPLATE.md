# Pull Request

## What?

<!-- Briefly describe what this PR changes. -->

*
*
*

## Why?

<!-- Explain why this change is needed and link it to the roadmap. -->

**Need:**

**Roadmap item:**

**Related ADR:** `ADR-XXX` / `None`

## How to test / verify?

<!-- Explain how the reviewer can verify that the change works as expected. -->

### Automated checks

> `terraform fmt`, `terraform validate` and secret scanning are enforced by CI.

* [ ] CI pipeline passes

### Manual verification

* [ ] `terraform plan` has been reviewed
* [ ] All planned resource changes are expected
* [ ] Functional checks specific to this change pass

## Checklist

### Security

* [ ] No secrets or sensitive information are hardcoded or committed
* [ ] IAM/RBAC and network access follow least-privilege principles
* [ ] The change complies with the project's security requirements

### Cost & Lifecycle

* [ ] The cost impact of the change has been considered
* [ ] Expensive or temporary resources have a clear teardown strategy
* [ ] The change remains within the project's budget constraints

### Infrastructure & Architecture

* [ ] Resources follow the project's naming/tagging conventions
* [ ] No manual infrastructure change is required outside Terraform
* [ ] Rollback or recovery has been considered where applicable

### Documentation & Decisions

* [ ] Documentation has been updated if required
* [ ] The ADR field above accurately reflects whether this change requires an architectural decision

## Notes for the reviewer

<!-- Highlight important trade-offs, limitations or areas requiring particular attention. -->

*
*
*
