# Alert on security-relevant control-plane operations with Activity Log alerts

- Status: accepted
- Date: 2026-10-29
- Last reviewed: 2026-12-10 (amendment: security alerts managed outside both pipelines)

## Context and problem statement

L4 identified an attack path available to anyone holding the token of the CI apply identity `app-lp-tc-ci`:

1. modify the Key Vault diagnostic setting to stop sending `AuditEvent` (`Microsoft.Insights/diagnosticSettings/write`);
2. grant itself *Key Vault Secrets User*, which the ABAC condition of the CI role allowed for any service principal until 2026-10-31 (`Microsoft.Authorization/roleAssignments/write`);
3. add its IP address to the vault firewall (`Microsoft.KeyVault/vaults/write`);
4. read the secrets;
5. revert every change.

Once step 1 is done, steps 3 and 4 leave no trace in `AZKVAuditLogs`. Every step except the secret read is a control-plane operation recorded in the Activity Log, which is fed by the platform, needs no diagnostic setting and cannot be disabled or modified from the subscription. Until L6, nobody was notified of these operations.

DORA pillar 2 requires the ability to detect ICT-related incidents. Roadmap item L6 requires at least two alert rules, tested with a real trigger. Lumina Pay has five people, no security operations centre and no on-call rotation: alerts must be rare and actionable, or they will be ignored.

The recipient address is personal data, and the repository will be public, including its workflow logs.

The problem is to decide which operations raise an alert, on which signal, how notifications are delivered, and how the alerting itself is protected against a compromised CI identity.

## Decision Drivers

**Eliminatory**
- An alert must not depend on a configuration that the attacker switches off at the first step of the attack path
- Each alert must be tested with a real trigger
- The recipient address must not appear in the repository or in public workflow logs

**Trade-off**
- Detection delay
- Volume of alerts and risk of alert fatigue
- Cost
- Protection of the alerting configuration against the CI identity
- Operational simplicity for a five-person team

## Considered Options

- Log search alerts on `AZKVAuditLogs` in Log Analytics
- Activity Log alerts managed by Terraform through the CI
- Microsoft Sentinel analytics rules

## Decision outcome

Chosen option: Activity Log alerts managed by Terraform through the CI, complemented by a small set of guard alerts kept out of reach of the CI.

**Amended on 2026-12-10:** the security alerts that watch the pipeline identities themselves (role assignments, locks, policies, the Web App identity) are managed in `bootstrap/` by an administrator, outside both the CI and the governance pipeline. See *Security alerts managed outside both pipelines* below.

### Alerts managed by the CI

| Alert | Scope | Operation (status `Succeeded`) | Attack step covered |
|---|---|---|---|
| `alert-lp-tc-d-gwc-kv-001` | Key Vault | `Microsoft.KeyVault/vaults/write` | 3, firewall opening, and 5 |
| `alert-lp-tc-d-gwc-diag-001` | Development resource group | `Microsoft.Insights/diagnosticSettings/write` | 1, blinding of the logs, and 5 |

- The status filter is `Succeeded`: without it, each operation raises several alerts (`Started`, then the result). Failed attempts are not alerted on for now.
- The diagnostic setting alert is scoped to the resource group because a diagnostic setting is an extension resource of the vault; it also covers diagnostic settings added later to other resources.
- Both alerts notify the action group `ag-lp-tc-d-gwc-001` by email, with the common alert schema.
- The recipient address comes from the repository secret `ALERT_EMAIL_ADDRESS`, passed as `TF_VAR_alert_email_address` to every workflow that runs Terraform. GitHub masks secret values in workflow logs, and the Terraform variable is marked `sensitive`.
- The CI custom role holds `read` and `write` on action groups and Activity Log alerts, without `delete`.
- The vault alert also fires on every legitimate `kv-admin-session.sh` session. This is intended: the operation is identical to an attacker's and only the context distinguishes them, so each opening is confirmed by a human. It is acceptable because sessions are rare.

### Guard alerts kept out of reach of the CI

With `actionGroups/write` and `activityLogAlerts/write`, a compromised CI identity can redirect the action group to its own address or disable the alerts before running the attack path, without deleting anything. A third alert on these operations, managed by the CI and sent through the same action group, would notify the attacker: the watcher would report to a channel the attacker controls.

The alerting configuration is therefore watched by a guard set that the CI cannot modify:

- a dedicated resource group, `rg-lp-tc-d-gwc-sec-001`, protected by a `CanNotDelete` lock;
- the action group `ag-lp-tc-d-gwc-guard-001` in that resource group;
- the Activity Log alerts `alert-lp-tc-d-gwc-guard-ag-001` and `alert-lp-tc-d-gwc-guard-alert-001`, stored in that resource group and scoped to the development resource group, on `Microsoft.Insights/actionGroups/write` and `Microsoft.Insights/activityLogAlerts/write`.

The guard set is created and maintained manually by an administrator with `bootstrap/guard-alerts.sh`, like the CI custom roles.

The guard set does not watch itself: a change to the guard action group or to the guard alerts raises no alert. This is accepted because only an administrator can modify the guard resource group.

### Resource group deletion removed from the CI

Before building the guard set, the role assignments of the CI identity were listed. Besides the development resource group role, the CI holds two custom roles at the **subscription** scope: *TerraCloud Terraform RG Manager* and *TerraCloud Terraform Policy Manager*. The first one included `Microsoft.Resources/subscriptions/resourceGroups/delete`.

According to Microsoft documentation, this is the only permission required to delete a resource group: no permission is needed on the resources it contains, and it supersedes delete actions listed in `notActions`. A compromised CI identity could therefore delete any resource group of the subscription in a single operation, including the guard set, the development resource group and `rg-lp-tc-state-gwc-001`, which holds the Terraform state. This bypassed every "no delete for the CI" decision of ADR-0011, ADR-0012 and this ADR.

Two controls were applied on 2026-10-29:

- **Preventive:** `resourceGroups/delete` was removed from the RG Manager role. The CI never deletes a resource group: the destroy only targets the ephemeral layer inside the development resource group.
- **Defence in depth:** `CanNotDelete` locks on `rg-lp-tc-state-gwc-001` and `rg-lp-tc-d-gwc-sec-001`. A lock blocks deletion for every principal, including an Owner, until it is removed, and removing it requires `Microsoft.Authorization/locks/*`, which the CI does not hold. The development resource group is not locked, because a lock is inherited by its resources and would block the destroy of the ephemeral layer.

### Delegation condition restricted to the Web App identity

The alerts detect step 2 of the attack path with a delay of several minutes; they do not prevent it. On 2026-10-31, the ABAC condition attached to the CI role assignment on the development resource group was restricted:

| | Before | After |
|---|---|---|
| Roles the CI may assign or remove | `AcrPull`, `Key Vault Secrets User` | `AcrPull`, `Key Vault Secrets User`, `Monitoring Metrics Publisher` |
| Principals the CI may assign them to | Any service principal (`PrincipalType`), including the CI itself | Only `id-lp-tc-d-gwc-001` (`PrincipalId`) |

The restriction applies to both the creation (`@Request`) and the deletion (`@Resource`) of role assignments. A compromised CI identity can no longer grant itself, or an identity created by an attacker, access to the secrets: step 2 is now blocked preventively. `Monitoring Metrics Publisher` is added for the Web App to send telemetry to Application Insights with its managed identity (L6).

The condition is versioned in `bootstrap/ci-dev-role-condition.txt` and applied manually: the CI cannot modify the condition that restricts it.

### Security alerts managed outside both pipelines (amendment of 2026-12-10)

**Context.** The L8 purple team exercise (report v1.3) found three gaps: no alert on role assignments (F11), none on lock deletion (F7), none on policy changes or on the attachment of `id-lp-tc-d-gwc-001` (F6). Since 2026-12-10, `Policy Manager` belongs to a dedicated governance identity with its own pipeline. The new rules therefore watch **both** pipeline identities: the CI for role assignments, locks and identity attachment, the governance identity for policy changes.

**Options.** (A) in `environments/dev`, applied by the CI; (B) in `governance/`, applied by the governance identity; (C) in `bootstrap/`, applied by an administrator. A and B were rejected for the reason that created the guard set: a rule managed by the identity it watches is not a control against that identity, and with B the governance identity would manage the rule that reports its own policy changes. **C was chosen.** Unlike the guard set, these rules are declared in Terraform (`bootstrap/security-alerts.tf`), so a plan shows their drift.

**Rules** (stored in `rg-lp-tc-d-gwc-sec-001`, notifying the guard action group, which Terraform only reads):

| Alert | Scope | Signal | Finding |
|---|---|---|---|
| `alert-lp-tc-d-gwc-rbac-write-001` | Subscription | `Microsoft.Authorization/roleAssignments/write`, `Succeeded` | F11 |
| `alert-lp-tc-d-gwc-rbac-delete-001` | Subscription | `Microsoft.Authorization/roleAssignments/delete`, `Succeeded` | F11 |
| `alert-lp-tc-d-gwc-lock-delete-001` | Subscription | `Microsoft.Authorization/locks/delete`, `Succeeded` | F7 |
| `alert-lp-tc-d-gwc-policy-assign-write-001` | Subscription | `Microsoft.Authorization/policyAssignments/write`, `Succeeded` | F6 |
| `alert-lp-tc-d-gwc-policy-assign-delete-001` | Subscription | `Microsoft.Authorization/policyAssignments/delete`, `Succeeded` | F6 |
| `alert-lp-tc-d-gwc-policy-def-write-001` | Subscription | `Microsoft.Authorization/policyDefinitions/write`, `Succeeded` | F6 |
| `alert-lp-tc-d-gwc-policy-def-delete-001` | Subscription | `Microsoft.Authorization/policyDefinitions/delete`, `Succeeded` | F6 |
| `alert-lp-tc-d-gwc-policy-exempt-write-001` | Subscription | `Microsoft.Authorization/policyExemptions/write`, `Succeeded` | F6 |
| `alert-lp-tc-d-gwc-policy-deny-001` | Subscription | Category `Policy`, `Microsoft.Authorization/policies/deny/action`, any status | F6 |
| `alert-lp-tc-d-gwc-mi-changes-001` | `id-lp-tc-d-gwc-001` | Any `Administrative` event, `Succeeded` | F6 |

**Facts verified before writing the rules.**

- Requests refused by RBAC (`AuthorizationFailed`) are not written to the Activity Log (retest T5 on 2026-12-10, as already observed in S1): no rule can alert on them. Requests denied by Azure Policy are written, in the `Policy` category with the status `Failed`.
- The attachment of the identity is recorded on the identity as `Microsoft.ManagedIdentity/identityChanges/assignUserAssignedIdentity/action`, with the target only in `parentResourceId`. Azure refuses this operation name as an alert condition (`UnsupportedCondition`), and accepts `userAssignedIdentities/assign/action`, which is never written to the Activity Log. The rule `mi-changes` therefore has no operation filter: it covers the attachment and also changes to the identity or its federated credentials.

**Apply and test.** The rules are applied from an up-to-date `main` with `scripts/alerts/apply-security-alerts.sh`, which only accepts a plan that creates these rules with the ADR-0004 tags. Detection test T6 (`scripts/alerts/t6-detection-test.sh`) triggered every rule with a benign action on throwaway objects and passed 10/10 (see *More Information*).

## Rejected options

Log search alerts on `AZKVAuditLogs` were rejected as the primary mechanism because they depend on the Key Vault diagnostic setting, which is exactly what the attacker modifies at step 1. They also add an evaluation cost per rule. They remain useful later for patterns that only data-plane logs reveal, such as `403` responses on secrets outside the expected Web App startup pattern.

Microsoft Sentinel was rejected because its ingestion cost is incompatible with the project budget in continuous operation. It remains a time-boxed demonstration in L8.

## Consequences

**Positive**

- The two most revealing steps of the attack path raise an alert, even if the attacker has cut the Key Vault logs first
- The alerts are evaluated by Azure on the Activity Log, without depending on Log Analytics
- No additional cost: Activity Log alerts and email notifications are within the free allowance
- The recipient address does not appear in the repository or in public workflow logs
- The CI cannot delete the alerts, and cannot modify the guard alerts
- The CI can no longer delete any resource group, and the resource groups holding the Terraform state and the guard set are locked against deletion
- Step 2 of the attack path is blocked preventively by the delegation condition, not only detected
- A drift on the diagnostic setting is both alerted on and repaired by the next pipeline apply
- Since 2026-12-10, role assignment changes, lock deletions, policy changes and denials, and events on the Web App identity raise an alert anywhere in the subscription, through rules that neither pipeline identity can modify and that Terraform declares

**Negative**

- Measured detection delay of 3 to 14 minutes: the alerts reduce the time an intrusion goes unnoticed but do not block it
- Activity Log alerts cannot filter on the content of an operation: the vault alert fires on any successful write, not only on firewall changes
- One administrative session produces four emails, one per successful write on the vault
- Activity Log alerts always have severity `Sev4`, which is not configurable: security alerts arrive labelled as the lowest severity
- The CI can still modify the alerts it manages; this is detected by the guard alerts, not prevented
- The guard set is managed manually outside Terraform: it can drift without being detected, it does not watch itself, and it does not protect against a compromised administrator account
- The delegation condition depends on the principal ID of `id-lp-tc-d-gwc-001`: if the identity is recreated, for instance during the L9 rebuild test, the condition must be updated before the role assignments, otherwise the apply fails
- Until 2026-12-10, the CI held the Policy Manager role at the subscription scope and policy changes raised no alert. Both points were resolved on 2026-12-10: the role moved to a dedicated governance identity, and policy changes now raise an alert (amendment above)
- The locks also block deletions by the administrator: they must be removed deliberately before any planned deletion, such as the L9 rebuild test
- Notifications go to a personal address rather than a shared mailbox; an unverified or unsubscribed address silently stops all notifications
- Every workflow that runs Terraform now requires the `ALERT_EMAIL_ADDRESS` secret, including destroy
- The rules of the amendment only see successful changes: refused attempts stay invisible without Entra ID sign-in logs, which require Entra ID P1
- `rbac-write` also fires on legitimate administrator applies of `bootstrap/`, and `mi-changes` on every recreation of the Web App: each needs a human to confirm the context
- All the security alerts now share the guard action group: a redirection of that action group by an administrator account would silence them all

## More Information

- Evidence collected on 2026-10-29 (times in UTC):

  | Test | Operation | Alert fired | Delay |
  |---|---|---|---|
  | Administrative session (`kv-admin-session.sh`) | Four successful `vaults/write` between 00:27:59 and 00:29:42 | 00:34:56, four emails | 5 to 7 minutes |
  | Attack step 1 replayed: `AuditEvent` replaced by `AzurePolicyEvaluationDetails` | `diagnosticSettings/write` by the administrator at 00:35:55 | 00:39:56 | 4 minutes |
  | Drift repaired by the pipeline apply | `diagnosticSettings/write` by the CI identity at 00:41:22 | 00:54:57 | 13.5 minutes |
  | Guard test: Key Vault alert disabled, as an attacker would before the attack path | `activityLogAlerts/write` by the administrator at about 19:52 | 19:54:56, guard action group | about 3 minutes |
  | Guard test: alert re-enabled by the pipeline apply | `activityLogAlerts/write` by the CI identity at about 19:57 | 20:04:56, guard action group | about 8 minutes |

- Detection test T6 of the amendment, on 2026-12-10 (evidence `evidence/t6-detection-20261210T200536Z`): one benign action per rule between 20:05:41 and 20:07:18 UTC; all ten rules fired, with delays from 2 min 40 s to 8 min 53 s. The alerts fired at 20:09:57–58 and 20:14:57–15:00, which supports the five-minute batch observation below. The rule `mi-changes` was triggered by a write on the identity; its firing on an actual attachment is to be observed at the next recreation of the Web App.
- The delay of Activity Log alerts is not constant and no delivery time is guaranteed. Measured delays range from 3 to 14 minutes over six real triggers. The worst observed case is retained: about 15 minutes is used as the working hypothesis for the incident notification runbook.
- Observation, not confirmed by documentation: every alert fired at second 56 of a minute ending in 4 or 9, which suggests that Activity Log alerts are evaluated in batches every five minutes. The delay would then combine the ingestion delay of the event into the Activity Log and the wait for the next evaluation cycle.
- `az monitor activity-log alert update --enabled false` failed with `ScopeIsInvalid` on an alert scoped to the vault, although Terraform had created it with the same scope. The guard test used a partial update through the API instead (`az rest --method patch` with `{"properties":{"enabled":false}}`), which is also what an attacker would do.
- Azure requires the recipient to verify the address before delivering notifications. This verification does not protect against a redirection to an address controlled by the attacker.
- The diagnostic setting declares `metric { category = "AllMetrics" enabled = false }`. Without it, every plan showed a permanent drift, and every apply would have raised a diagnostic setting alert.
- On 2026-10-29, the destroy workflow failed because `TF_VAR_alert_email_address` was missing; the ephemeral layer was destroyed locally as an exception to the process, and the variable was then added to the destroy workflow.
- On its first run, `bootstrap/guard-alerts.sh` was launched with a placeholder address. Because `az monitor action-group create` rewrites an existing action group, the guard action group was silently redirected to a non-existent address, which reproduced the redirection scenario by accident without raising any alert. The script now refuses placeholder addresses and displays the recipient before confirmation; the guard action group was then restored and its address verified.
- On 2026-12-10, the first apply of the amendment created nine rules out of ten: Azure refused the attachment operation as an alert condition only at apply time, as it had refused a policy alias in L8 (report v1.3, Section 12.3). A plan does not validate alert conditions.
- Follow-up actions:
  - Done on 2026-10-29: guard set and locks versioned in `bootstrap/guard-alerts.sh`, re-runnable without error, with the recipient address read from an environment variable.
  - Done on 2026-10-31: ABAC condition restricted to the principal ID of `id-lp-tc-d-gwc-001`.
  - Partly done on 2026-12-10: the delegation condition was reviewed statically with the role definitions of the CI identity (retest T5a: it only allows `AcrPull`, `Key Vault Secrets User` and `Monitoring Metrics Publisher`). The negative test with the CI identity, assigning a role to another principal and confirming the refusal, remains open.
  - Add the update of the delegation condition to the L9 rebuild runbook, between the creation of the identity and its role assignments.
  - Done on 2026-12-10: alerts at the subscription scope on policy assignment and definition changes, and `Policy Manager` removed from the CI identity (amendment above; report v1.3, F6).
  - Add a drift check between `bootstrap/` and the role definitions applied in Azure, which would have detected a broader role earlier.
  - Write one runbook entry per alert: what it means, how to tell a legitimate session from an intrusion, what to do.
  - Evaluate a log search alert on `403` responses on secrets, excluding the expected startup pattern of the Web App identity (L6 or L8).
  - Export the Activity Log to the Log Analytics workspace to correlate control-plane and data-plane events in a single query.
  - Observe `alert-lp-tc-d-gwc-mi-changes-001` on an actual attachment of the identity.
  - The guard alerts watch `write` only, and the guard action group is watched by no rule (backlog).
- This decision must be revisited if:
  - a production environment is deployed, in which case alerts should be routed to a shared mailbox or an on-call tool and the alerting configuration owned by a separate team;
  - the number of administrative sessions makes the vault alert noisy;
  - a SIEM is introduced, which would correlate the attack path steps into a single incident.
- ADR-0009 defines the administrative session that triggers the vault alert.
- ADR-0011 and ADR-0012 apply the same "no delete for the CI" reasoning to the Terraform state and to the logs.
- ADR-0012 defines the diagnostic setting watched by the second alert.