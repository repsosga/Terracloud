# Runbook: incident response and notification

Last reviewed: 2026-11-02

> This runbook is a working synthesis for the TerraCloud project, not legal advice. Thresholds and time limits are summarised from Regulation (EU) 2022/2554 (DORA), Commission Delegated Regulation (EU) 2024/1772 (classification) and Commission Delegated Regulation (EU) 2025/301 (content and time limits of reports). Always check the current texts and the CSSF requirements before a real notification.

## Purpose

This runbook tells the on-duty member of the Lumina Pay IT team what to do when an alert fires: how to confirm the incident, how to decide whether it is a major ICT-related incident under DORA, who to notify and within which time limits. It covers roadmap item L6 "incident notification runbook" (DORA pillar 2).

## Roles

Lumina Pay has a five-person IT team and no security operations centre. Roles are assigned per incident, not per person.

| Role | Responsibility |
|---|---|
| **Incident lead** | First person to acknowledge the alert. Confirms the incident, coordinates the response, keeps the timeline |
| **Classification owner** | Head of IT, or the incident lead if unavailable. Decides whether the incident is major and starts the notification clock |
| **Communication owner** | Prepares the notifications to the CSSF, the clients and, for personal data breaches, the data protection authority |

## Response flow

1. **Acknowledge** the alert and record the time: it is the start of the timeline.
2. **Confirm** with the entry of the alert below. A notification is not an incident until it is confirmed.
3. **Contain**: stop the ongoing damage before investigating further.
4. **Classify** as soon as the impact is known (see "Is it a major incident?"). Record the classification time: it starts the 4-hour clock.
5. **Notify** within the time limits if the incident is major.
6. **Recover**, then confirm with `scripts/smoke-test.sh`. Do not wait for the "Resolved" notification of the availability alert, which arrives several minutes after the actual recovery.
7. **Write the post-incident review** within five working days: timeline, root cause, what worked, what to change.

Keep a single timeline from step 1: time of each alert, each action and each decision, with the person who made it. Every report below is built from it.

## Is it a major incident?

Under Delegated Regulation (EU) 2024/1772, the classification is a two-step test.

**Step 1: are critical services affected?** For Lumina Pay, the payment platform supports a critical or important function: any incident affecting the Web App, its secrets or its data passes step 1. An incident limited to the development environment does not.

**Step 2: either of the following conditions.**

- **A** — a successful, malicious and unauthorised access to network and information systems occurred, which may result in data losses; **or**
- **B** — at least two of the other criteria below reach their materiality threshold.

| Criterion | Threshold (summary, see Article 9 of the regulation) |
|---|---|
| Clients, counterparts, transactions | More than 10 % of the clients using the affected service, or more than 100,000 clients, or more than 30 % of financial counterparts, or more than 10 % of the daily number or value of transactions, or relevant clients or counterparts affected |
| Duration and service downtime | Incident longer than 24 hours, or service downtime longer than 2 hours for ICT services supporting critical or important functions |
| Geographical spread | Impact in at least two Member States |
| Data losses | Impact on the availability, authenticity, integrity or confidentiality of data with adverse effects on the business or on regulatory compliance |
| Reputational impact | Media coverage, repeated complaints from clients, inability to meet regulatory requirements, or likely loss of clients |
| Economic impact | Costs and losses above 100,000 EUR |

**Practical reading for Lumina Pay**

- A **total outage of the platform** affects all clients (more than 10 %): one criterion is met immediately. It becomes major when a second criterion is met, typically a **downtime longer than 2 hours** or clients in at least two Member States, which is the normal case for a platform serving European businesses.
- A **confirmed malicious access** to the Key Vault or its secrets in production is major through condition A, whatever its duration.
- When in doubt, classify early: a late classification does not delay the 24-hour backstop.

## Notification time limits

| Report | Time limit | Sent to |
|---|---|---|
| **Initial notification** | As early as possible, within **4 hours of the classification** as major, and no later than **24 hours after becoming aware** of the incident | CSSF |
| **Intermediate report** | Within **72 hours of the initial notification**, then updated when the status changes significantly or when regular activities have been recovered | CSSF |
| **Final report** | No later than **one month after the latest intermediate report** | CSSF |
| **Clients** | Without undue delay, if the major incident has an impact on their financial interests, with the measures taken to mitigate its effects (DORA, Article 19(3)) | Affected clients |
| **Personal data breach** | Within **72 hours of becoming aware** of it, unless the breach is unlikely to result in a risk to individuals (GDPR, Article 33); data subjects informed without undue delay if the risk is high (Article 34) | CNPD (Luxembourg data protection authority), data subjects |

A single incident can trigger both DORA and GDPR notifications: for example, a malicious access to the Key Vault exposing secrets that protect client data.

The templates and the submission channel of the CSSF must be checked before any real notification.

## Alert entries

### Availability alert — `alert-lp-tc-d-gwc-health-001` (severity 1)

**Meaning:** at least 3 of the 5 test locations failed to get `200` from `/health`.

**Confirm**
```bash
scripts/smoke-test.sh 5
```
- All calls succeed: the outage may already be over; check `AppAvailabilityResults` for its duration.
- Calls fail: the platform is down for clients.

**Investigate**
```bash
az webapp show -g rg-lp-tc-d-gwc-001 -n webapp-lp-tc-d-gwc-001de4d93ee --query "{state:state, availability:availabilityState}" -o table
az monitor activity-log list -g rg-lp-tc-d-gwc-001 --offset 2h \
  --query "[?contains(operationName.value, 'Microsoft.Web')].{time:eventTimestamp, op:operationName.value, caller:caller, status:status.value}" -o table
```
Look for a stop, a restart, a deployment or a configuration change just before the outage.

**Classify:** start the downtime count from the first failed test. A downtime approaching 2 hours on the production platform is a strong sign of a major incident.

**Measured behaviour (2026-11-02):** alert 5 minutes after the outage started, resolution notification 7 minutes after recovery.

### Key Vault written — `alert-lp-tc-d-gwc-kv-001`

**Meaning:** a successful write on the Key Vault configuration, typically a firewall change. Every legitimate `kv-admin-session.sh` session triggers it (four notifications per session).

**Confirm:** is a team member running an administrative session right now? Ask before investigating.

```bash
KV_ID=$(az keyvault show -n kv-tc-d-gwc-001de4d93ee --query id -o tsv)
az monitor activity-log list --resource-id "$KV_ID" --offset 2h \
  --query "[?operationName.value=='Microsoft.KeyVault/vaults/write'].{time:eventTimestamp, caller:caller, status:status.value}" -o table
```

- The caller is a team member with a known session: legitimate, close the alert.
- The caller is the CI identity outside a pipeline run, or an unknown identity, or nobody claims the session: **treat as a security incident**.

**Contain:** close the vault firewall, remove any unknown role assignment on the vault, and check the reads that followed in `AZKVAuditLogs` (if logging was not cut). If the CI identity is involved, disable its federated credentials until the investigation is complete.

**Classify:** a confirmed malicious access to production secrets is major through condition A.

### Diagnostic setting changed — `alert-lp-tc-d-gwc-diag-001`

**Meaning:** a diagnostic setting was written in the development resource group. This is the first step of the known attack path: blinding the Key Vault audit logs.

**Confirm**
```bash
az monitor diagnostic-settings show --name diag-lp-tc-d-gwc-kv-001 --resource "$KV_ID" \
  --query "logs[].{category:category, enabled:enabled}" -o table
```
- `AuditEvent` enabled and the write made by the pipeline during an apply: legitimate.
- `AuditEvent` disabled, or a write outside any pipeline run: **treat as a security incident**. Re-enable collection by running the apply workflow, then follow the Key Vault entry above, since the attacker may have acted while logs were cut. The Activity Log keeps the control-plane trace of that period.

### Guard alerts — `alert-lp-tc-d-gwc-guard-ag-001` and `alert-lp-tc-d-gwc-guard-alert-001`

**Meaning:** an action group or an Activity Log alert was written in the development resource group: someone may be redirecting or disabling the alerts.

**Confirm**
```bash
az monitor activity-log list -g rg-lp-tc-d-gwc-001 --offset 6h -o json \
  | jq -r '.[] | select(.operationName.value | ascii_downcase | test("actiongroups/write|activitylogalerts/write"))
           | [.eventTimestamp, .caller, .status.value, .resourceId] | @tsv'
```
Filter case-insensitively: Azure writes these operation names with varying case.

- A pipeline apply that changes the alerting configuration, or the automatic creation of the "Application Insights Smart Detection" action group by Azure: legitimate.
- Any other caller, or a redirected email address: **treat as a security incident**, restore the alerting configuration through the pipeline, and check every other alert for the same period.

## After the incident

- Post-incident review within five working days, blameless: the goal is to change the system, not to find a culprit.
- Update this runbook if a step was missing or wrong.
- Record the consumed error budget for availability incidents (`docs/slo.md`).

## References

- Regulation (EU) 2022/2554 (DORA), Articles 18 and 19
- Commission Delegated Regulation (EU) 2024/1772: classification criteria and materiality thresholds
- Commission Delegated Regulation (EU) 2025/301: content and time limits of the initial notification, intermediate and final reports
- Regulation (EU) 2016/679 (GDPR), Articles 33 and 34
- ADR-0013: security alerts and guard set; ADR-0014: availability alert; `docs/slo.md`