# Deny network access to the Kudu SCM site by default

- Status: accepted
- Date: 2026-10-20

## Context and problem statement

Every App Service Web App exposes two sites with separate access restrictions: the main site, which serves the application, and the SCM site (Kudu), which provides administration and diagnostic features such as log streaming, environment inspection and deployment APIs.

After L2 and the first part of L3, the TerraCloud Web App had `scm_ip_restriction_default_action = "Allow"` and `scm_use_main_ip_restriction = false`. The SCM site `webapp-lp-tc-d-gwc-001de4d93ee.scm.azurewebsites.net` was therefore reachable from the Internet. Its only protection was identity: Microsoft Entra ID authentication, with basic authentication disabled since L2.

Kudu runs next to a workload that holds the user-assigned identity `id-lp-tc-d-gwc-001` (ADR-0005) and resolves `APP_DEMO_SECRET` from a Key Vault that is closed to the public network. Lumina Pay's real use of Kudu is close to zero: deployments go through Terraform and `image.auto.tfvars` (ADR-0006), and the only routine use would be `az webapp log tail`, which relies on the SCM site.

DORA pillar 1 requires access control and a reduced attack surface, proportionate to the size and risk profile of the entity. ADR-0009 already defines how the five-person IT team reaches a closed administrative endpoint: a time-limited opening restricted to a single IP, with automatic closure.

The problem is to decide whether the SCM site must be closed to the network, and if so, how the team accesses it when needed.

## Decision Drivers

**Eliminatory**
- The main site must remain publicly reachable, since it serves the application
- Terraform and the CI pipeline must keep managing the Web App

**Trade-off**
- Reduction of the attack surface reachable from the Internet
- Visibility of any access to the administration plane
- Actual operational need of the team for Kudu
- Infrastructure cost
- Consistency with the administrative access model of ADR-0009
- Operational effort for a five-person IT team

## Considered Options

- Keep the SCM site public and rely on Entra ID only
- Deny network access to the SCM site by default, with a time-limited opening restricted to a single IP
- Deny network access to the SCM site permanently, with no team access
- Add a private endpoint to the Web App

## Decision outcome

Chosen option: deny network access to the SCM site by default, with a time-limited opening restricted to a single IP.

The Web App declares:

- `scm_ip_restriction_default_action = "Deny"`
- `scm_use_main_ip_restriction = false`, written explicitly because inheriting the rules of the public main site would reopen Kudu

The main site is unchanged and remains public. The closure applies to the network layer, independently of Entra ID: by default, even an authorized user is refused before authentication.

When the team needs Kudu, access is opened for a single `/32` IP, for a limited duration and with a stated reason, through a dedicated session script that follows the ADR-0009 model. The script registers the closure before any opening, removes every SCM rule on exit and verifies the final state.

The closure does not prevent a principal holding write access on the Web App configuration, such as the CI apply identity or an Owner, from reopening Kudu through Azure Resource Manager, which is not subject to SCM access restrictions. It forces that principal to perform an ARM write (`Microsoft.Web/sites/config/write`) recorded in the Activity Log, which will become a detection with the L6 alert, and it removes any exposure to attackers without that privilege.

Keeping the SCM site public was rejected because it leaves an administration endpoint exposed to scanning, enumeration and any pre-authentication vulnerability of Kudu, for no operational benefit.

A permanent closure with no team access was rejected because the team would lose its only interactive diagnostic tool before centralized logging is in place (L6). It remains a valid target once application logs are available in Log Analytics.

A private endpoint on the Web App was rejected because it applies to both sites: disabling public access would also make the application private, which contradicts the eliminatory driver. It would also require a private administrative access path, which ADR-0009 already rejected as disproportionate (Bastion, VPN gateway).

## Consequences

**Positive**

- The SCM site is no longer reachable from the Internet without an explicit opening
- Any opening requires an ARM write recorded in the Activity Log
- No additional cost: the control is a Web App attribute, with no Premium tier or private endpoint
- The ephemeral Web App is recreated closed at every session
- Any opening made outside Terraform is detected by `terraform plan` and removed by the next apply (verified)
- The access model is consistent with ADR-0009
- Terraform, the health check and the image pull are not affected

**Negative**

- `az webapp log tail` and the Kudu tools are unavailable until access is explicitly opened
- A principal with write access on the Web App configuration can still reopen Kudu through ARM; the closure provides visibility, not prevention, against such a principal
- Until the L6 alert exists, an ARM write that reopens Kudu is recorded but nobody is notified
- Unlike the Key Vault session, there is no just-in-time role on the identity side: Entra ID access to Kudu relies on standing roles (permanent Owner, PIM out of budget)
- The fail-closed behaviour of Terraform depends on the provider tracking `scm_ip_restriction` when it is not declared; this was verified on azurerm 3.117.1 only
- The session script duplicates part of the logic of `kv-admin-session.sh`

## More Information

- Evidence collected on 2026-10-19:

  | # | Step | Result |
  |---|------|--------|
  | 1 | Web App recreated by Terraform, request to the SCM site | `403 Ip Forbidden` (`x-ms-forbidden-ip` header): refused by the network layer |
  | 2 | `/32` rule added manually on the SCM site | `401 Unauthorized`: the network lets the request through and Entra ID takes over |
  | 3 | `terraform plan` | In-place update removing the manual rule: the drift is detected |
  | 4 | `Terraform Dev - Apply` workflow, then request to the SCM site | `403 Ip Forbidden` from the previously allowed IP: the pipeline removes the opening |

- Safety nets if the session script fails to close access: the next apply removes the rule (step 4), the end-of-session destroy deletes the ephemeral Web App and its configuration, and the Activity Log records the opening.
- Follow-up actions:
  - Write a dedicated session script for the SCM site (not written: no such script in the repository or its history) and its runbook. Until then, openings are made manually with `az webapp config access-restriction add --scm-site true` and closed by the next apply or destroy.
  - Create an Activity Log alert on `Microsoft.Web/sites/config/write` for the Web App (L6).
  - Send App Service console and HTTP logs to Log Analytics, to reduce the need for Kudu (L6).
  - Re-run the drift test after the migration to azurerm 4.x.
- This decision must be revisited if:
  - the Web App becomes a durable resource, such as in production, which removes the end-of-session destroy safety net;
  - the team needs Kudu frequently;
  - a private endpoint is added to the Web App for other reasons;
  - just-in-time role activation becomes available.
- ADR-0005 defines the managed identity held by the workload next to Kudu.
- ADR-0006 defines the deployment mechanism, which does not rely on Kudu.
- ADR-0007 applies identity-based protection to the container registry; the SCM site is treated differently because it is an administration endpoint of the running workload, not a store of scanned images.
- ADR-0009 defines the administrative access model reused here.