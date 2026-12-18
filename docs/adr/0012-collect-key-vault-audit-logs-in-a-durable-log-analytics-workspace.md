# Collect Key Vault audit logs in a durable Log Analytics workspace

- Status: accepted
- Date: 2026-10-26

## Context and problem statement

The Key Vault `kv-tc-d-gwc-001de4d93ee` stores the secrets of the TerraCloud workload. It is closed to the public network and protected by Azure RBAC (ADR-0009). Until L4, nothing recorded who read which secret, when and from where. The Activity Log records control-plane operations on the vault, but not data-plane operations such as reading a secret.

Without these records, Lumina Pay cannot investigate the scenario identified in L3, a stolen managed identity token, nor detect unexpected access to secrets. DORA pillar 1 requires the protection and traceability of ICT assets, and pillar 2 requires the ability to detect and classify incidents.

Audit logs contain personal data: the user principal name of human callers and their IP addresses. Their retention must therefore remain limited (GDPR minimisation and storage limitation).

The project budget is about 100 EUR. Ingestion into Log Analytics is priced at 2.99 USD per GB in Germany West Central, with the first 5 GB per month free per billing account.

The CI apply identity manages the infrastructure through Terraform. If it could delete the logging resources, an attacker holding its token could erase the traces of an attack.

The problem is to decide where Key Vault audit logs are collected, how long they are kept, and which permissions the pipeline holds over them.

## Decision Drivers

**Eliminatory**
- Data-plane access to secrets must be recorded with the caller identity, the caller IP address and the result
- No shared key or static credential may be used to send or read logs

**Trade-off**
- Ability to query and alert on the logs
- Cost
- Integrity of the logs against a compromised pipeline identity
- Retention long enough for investigation, short enough for GDPR minimisation
- Survival of the logs across the destroy of the ephemeral layer
- Operational simplicity for a five-person IT team

## Considered Options

- Rely on the Activity Log only
- Send Key Vault resource logs to a storage account
- Send Key Vault resource logs to a durable Log Analytics workspace in the development resource group, managed by Terraform, without delete permission for the CI
- Send Key Vault resource logs to a workspace in a separate subscription managed by a security team

## Decision outcome

Chosen option: send Key Vault resource logs to a durable Log Analytics workspace in the development resource group, managed by Terraform, without delete permission for the CI.

The workspace `log-lp-tc-d-gwc-001` is configured as follows:

- `PerGB2018` pricing, 30-day retention, within the free retention period
- Daily ingestion cap of 3 GB. The worst case is about 9 USD per day, which the budget alerts would detect within one or two days. The normal volume is a few KB per session, so reaching the cap would require millions of Key Vault requests, which would themselves be visible in the logs ingested before the cap
- Local authentication disabled: logs can only be sent and read with Microsoft Entra ID

The diagnostic setting `diag-lp-tc-d-gwc-kv-001` sends the `AuditEvent` category to the resource-specific table `AZKVAuditLogs`. Key Vault metrics are not exported: they are already available for free in Azure Monitor Metrics.

Both resources are durable: they are not part of the ephemeral layer and cost nothing when idle.

The CI custom role holds only the following permissions on these resources:

- `Microsoft.OperationalInsights/workspaces/read` and `/write`
- `Microsoft.OperationalInsights/workspaces/sharedKeys/action`, required by Azure Resource Manager to link a diagnostic setting to a workspace (linked authorization check). With local authentication disabled, the shared keys grant no access to the data
- `Microsoft.Insights/diagnosticSettings/read` and `/write`

The CI holds no `delete` permission and no `purge/action` permission on the workspace or the diagnostic setting.

The Activity Log alone was rejected because it does not record data-plane operations: a secret read leaves no trace there.

A storage account destination was rejected because it does not support KQL queries or log alerts, which L6 requires. It remains a valid complement for long-term retention.

A workspace in a separate subscription was rejected because Lumina Pay uses a single subscription (ADR-0002) and has no separate security team. It is the target pattern for production.

## Consequences

**Positive**

- Every read of a secret is recorded with the caller identity, the caller IP address and the result
- The logs survive the destroy of the ephemeral layer
- A compromised CI identity cannot delete the workspace or purge its data
- Any change to the logging configuration is a control-plane operation recorded in the Activity Log, which no principal in the subscription can delete
- The logs provide the evidence base for the L6 alerts and the L8 purple team scenarios
- The expected cost is zero, within the free ingestion allowance

**Negative**

- The `write` permission still allows a compromised CI identity to modify the diagnostic setting, for example to stop sending the `AuditEvent` category; this would be recorded in the Activity Log but not prevented
- The `sharedKeys/action` permission allows the CI to read the workspace shared keys, which are unusable as long as local authentication remains disabled
- The full destroy planned for the L9 rebuild test will fail on these two resources; the rebuild runbook must delete them with an administrator account
- The logs contain personal data (user principal names, IP addresses), so access to the workspace must remain restricted
- The workspace sits in the same subscription and resource group as the resources it monitors: there is no separation of duties between the producers and the custodians of the logs
- Reaching the daily cap would stop ingestion until the next day
- Ingestion latency is 5 to 15 minutes, and up to 30 minutes for the first events of a new table: the logs support investigation and near-real-time alerting, not immediate blocking
- Every Web App startup produces expected `403` responses (see below), which naive alert rules would report as false positives

## More Information

- Evidence collected on 2026-10-23 and 2026-10-26:

  | Observation | Result |
  |---|---|
  | Destination table | Events land in `AZKVAuditLogs` (resource-specific mode) |
  | Administrative session (ADR-0009) | `VaultPut` recording the IP rule added to the firewall, then four `SecretList` refused with `403` followed by a `200` |
  | Cause of the administrative `403` | `IsAddressAuthorized = True`, `IsRbacAuthorized = False`, "Assignment: (not found)": RBAC propagation delay of the just-in-time role, about one minute |
  | Secret read by the Web App | `SecretGet` with `200` from `10.20.0.62`, an address of the `appint` subnet, by the user-assigned identity `id-lp-tc-d-gwc-001`; the token references the Web App resource (`xms_az_rid`) |
  | Refused attempts by the Web App | Each successful read is preceded by a `SecretGet` refused with `403` from one of the Web App's possible outbound addresses, in the `AppService.GermanyWestCentral` service tag, with the same identity and token: the platform tries the public route, which the vault firewall refuses, then succeeds through the virtual network integration and the private endpoint |
  | Token properties | Audience restricted to Key Vault, authentication by certificate (`appidacr = 2`), lifetime of about 24 hours, one cached token reused for all reads |
  | Unknown caller | `VaultGet` operations by "Azure Monitor System", a legitimate Microsoft service reading the vault configuration |

- The refused attempts from the Web App public outbound IP show the network control working with a valid token presented from the Internet, which is the stolen-token scenario discussed in L3. App Service outbound addresses are shared with other applications of the same scale unit, including other customers: allowing them in the vault firewall would open network access to unknown applications. This confirms the choice of a private endpoint.
- Ingestion price retrieved from the Azure Retail Prices API on 2026-10-21, in USD, for Germany West Central: 2.99 USD per GB for Analytics Logs, after the free allowance.
- Follow-up actions:
  - L6 alerts: reopening of the vault firewall (`VaultPut` with an added IP rule, or `Microsoft.KeyVault/vaults/write` in the Activity Log), changes to the diagnostic setting, daily cap reached, and `403` responses on secrets excluding the expected startup pattern of the Web App identity.
  - Export the Activity Log to the workspace (free ingestion) so that control-plane and data-plane events can be correlated in a single query (L6).
  - Make `kv-admin-session.sh` wait for the propagation of the just-in-time role before handing over, instead of failing on the first `403`.
  - Fix the extraction of the caller object identifier from the `Identity` column in the KQL queries.
- This decision must be revisited if:
  - a production environment is deployed, in which case logs should go to a workspace in a separate subscription with restricted access;
  - retention requirements from DORA, the CSSF or an auditor exceed 30 days, in which case an archive tier or a storage account destination should be added;
  - the log volume approaches the free allowance or the daily cap.
- ADR-0002 defines the single subscription that prevents a separate log subscription.
- ADR-0005 defines the user-assigned identity seen in the logs.
- ADR-0009 defines the administrative session whose traces appear in the logs.
- ADR-0011 applies the same "no delete for the CI" reasoning to the Terraform state.