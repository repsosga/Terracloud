# Manage the deployed image version through a versioned tfvars file
 
- Status: accepted
- Date: 2026-10-05
## Context and problem statement
 
The TerraCloud Web App runs a container image built by the CI pipeline, scanned by Trivy and pushed to the Azure Container Registry. Each image is tagged with the full Git commit SHA; no mutable `latest` tag is used.
 
Lumina Pay must be able to determine at any time which version of the application is deployed, who approved its deployment and how to return to the previous version. These requirements derive from DORA pillar 1, which covers ICT change management and traceability. The deployment mechanism must also remain simple enough for a five-person IT team and must not require additional privileges for the CI pipeline.
 
The problem is to decide which component owns the image version deployed on the Web App, and how a new version is promoted.
 
## Decision Drivers
 
**Eliminatory**
- The deployed version must be identifiable and traceable to an approved change
**Trade-off**
- Reviewability of each deployment
- Ease and speed of rollback
- Reproducibility of the deployment from the repository
- Absence of drift between Terraform and the deployed configuration
- No additional privileges for the CI pipeline
- Number of tools the team must master
- Deployment friction
## Considered Options
 
- Mutable `latest` tag with App Service continuous deployment
- Image tag passed by the CI pipeline at apply time (`-var image_tag=<sha>`)
- Image version updated outside Terraform by a deployment command, with Terraform ignoring the attribute
- Image version stored in a versioned tfvars file and changed through pull requests
## Decision outcome
 
Chosen option: image version stored in a versioned tfvars file and changed through pull requests.
 
The deployed image tag is declared in `environments/dev/image.auto.tfvars` through the `image_tag` variable. A validation rule requires a 40-character hexadecimal value, matching a full Git commit SHA. Deploying a new version consists of opening a pull request that changes this single line; once merged, the manual `Terraform Dev - Apply` workflow deploys it.
 
The mutable `latest` tag was eliminated because it does not identify the deployed version: the same tag can point to different images over time, and no approved change is associated with a deployment.
 
Passing the tag at apply time was rejected because the deployed version would exist only in the CI run and the Terraform state, not in Git. Any later apply without the same value would redeploy a different version.
 
Updating the image outside Terraform was rejected because two tools would own the same attribute. This creates drift, requires `ignore_changes` in Terraform and adds a second deployment mechanism for the team to operate.
 
## Consequences
 
**Positive**
 
- Each deployment corresponds to a reviewed and approved pull request, providing an auditable change history
- The Git history shows which version was requested, when and by whom
- Rollback consists of reverting a one-line pull request
- The deployment is reproducible from the repository alone, which supports the timed rebuild test planned in L9
- The CI pipeline needs no additional privileges: Terraform remains the only component that modifies the Web App
- The team uses a single tool for infrastructure and application deployment
**Negative**
 
- Each new version requires a dedicated pull request and a manual apply, which adds friction compared to continuous deployment
- The commit SHA must be copied manually from the build into the tfvars file, which is error-prone
- The validation rule checks the format of the tag, not the existence of the image in the registry; a valid but non-existent SHA is only detected when the Web App fails to pull the image
- Between the merge and the manual apply, the version declared in Git may differ from the version actually deployed
- Git commit SHA tags are unique by convention but not immutable in the registry: an image could be pushed again under an existing tag
## More Information
 
- Follow-up actions:
  - Evaluate tag locking in the Azure Container Registry, or pinning the image by digest, to make deployed versions immutable.
  - Evaluate a CI step that opens the version update pull request automatically after a successful build and scan, while keeping human approval of the merge.
  - Evaluate a pre-apply check verifying that the requested tag exists in the registry.
- This decision should be revisited if the deployment frequency makes one pull request per version impractical, or if deployment slots with automated rollback are introduced (L2 SHOULD).
- ADR-0005 defines the managed identity used by the Web App to pull the image.
 