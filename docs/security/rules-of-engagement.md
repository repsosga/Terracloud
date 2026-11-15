# Rules of Engagement — L8 Purple Team Exercise

| Field             | Value |
|-------------------|-------|
| Status            | Approved |
| Version           | 1.0 |
| Author            | DOBOZENDI Franklin |
| Last updated      | 2026-11-15 |
| Related documents | [Threat model](threat-model.md) · [ADR-0011](../adr/0011-accept-public-network-access-for-the-terraform-state-storage-account.md) · [ADR-0013](../adr/0013-0013-alert-on-security-relevant-operations-with-activity-log-alerts.md) · [Microsoft Cloud Unified Penetration Testing Rules of Engagement](https://www.microsoft.com/en-us/msrc/pentest-rules-of-engagement) |
| Approval record   | PR #<number>, merged into `main` |

Lifecycle: `Draft` → `Approved` (PR merged) → `Executed` (test window closed)
→ `Closed` (teardown verified, evidence archived). Each transition is a new PR.

## 1. Purpose and authorization

### 1.1 Purpose

This exercise validates the preventive control (ABAC condition restricting
role assignments by the CI identity) and the detective controls (ADR-0013
alerts) against scenarios S1 and S3 defined in the threat model. Scenario S2
demonstrates a known gap (the CI identity can still delete durable resources)
and validates its remediation by replaying the attack after the fix.

### 1.2 Authority to test

The tester holds the Owner role on subscription `6525b7a0…` and is the
account holder of that subscription, and is therefore the only party entitled
to authorize testing on it. All activities comply with the
[Microsoft Cloud Unified Penetration Testing Rules of Engagement](https://www.microsoft.com/en-us/msrc/pentest-rules-of-engagement).

Prohibited by these rules and out of scope: denial-of-service testing, testing
of tenants or shared Microsoft infrastructure the tester does not own, and use
of credentials that are not the tester's own. Scenario S1 simulates a stolen
CI token using a dedicated twin identity (`app-lp-tc-l8-twin`) created and
owned by the tester; no real CI credential is exfiltrated or reused.

### 1.3 Approval mechanism

This document is approved when PR #<number>, which introduces it, is merged
into `main` after all required checks pass. No test action starts before that
merge. Any change to scope, window or identities requires a new PR that
increments the version and is merged before the change takes effect.
If a change is needed during the test window, testing stops, the change is
approved through a new PR, and testing resumes only after that merge.

### 1.4 Roles

| Role                 | Typical holder at Lumina Pay           | Held by (this exercise) |
|----------------------|----------------------------------------|-------------------------|
| Test authorizer      | CISO, on behalf of the management body | Author                  |
| Attacker (red)       | Internal or external red team          | Author                  |
| Defender (blue)      | IT operations / SOC                    | Author                  |
| Kill switch holder   | Control team (white team) lead         | Author                  |

"Author" refers to the person named in the document metadata.

### 1.5 Known limitation

All roles are held by a single person, so segregation of duties — expected by
DORA and CSSF 22/806 for this kind of testing — is absent. Partial
compensating measures: every action, limit and stop condition is written and
approved before execution; the test is time-boxed; and every step produces
evidence that can be reviewed afterwards (Section 8).