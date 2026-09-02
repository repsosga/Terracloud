# Host the infrastructure in the West Europe Azure region

- Status: proposed
- Date: 2026-08-28

## Context and problem statement

Lumina Pay is a regulated payment institution that enables its clients to initiate cross-border transfers. As it is a financial company, Lumina Pay must comply with the DORA regulation and CSSF 22/806 circular requirements.

The company's infrastructure follows an Infrastructure as Code approach, the chosen cloud is Azure. For now a region must be selected to host it. The choice relies on several criteria such as latency, service availability, usage cost and data residency (proximity to Luxembourg).

The target workload runs on an App Service Plan (P1v3, PaaS production) with a comparative IaaS benchmark on a B2s_v2 VM.

## Decision Drivers

**Eliminatory**
- EU data residency
- Availability of a paired region

**Trade-off**
- Low latency to Luxembourg/end users
- Compute cost
- Target SKU available and deployable on the subscription
- Availability of targeted services

## Considered Options

From all European Azure regions, the two eliminatory criteria (EU residency, paired region) narrowed down the options to 5 serious candidates: France Central, West Europe, Sweden Central, Germany West Central, North Europe. After checking for the availability of the target SKUs on these 5 regions, it appeared that the SKU was not deployable on the subscription in North Europe. This leaves four candidates: France Central, West Europe, Sweden Central, Germany West Central.

## Decision outcome

Chosen option: West Europe, because it satisfies all criteria and is equivalent to the other finalists on every objective criterion, the final tie-break being region maturity. 
France Central and Sweden Central were eliminated because their quota requests were rejected on the subscription. Germany West Central and West Europe remained, and were equivalent on all objective criteria: identical compute and App service prices, comparable availability, and a latency gap within measurement noise. The choice between Germany West Central and West Europe came down to region maturity. West Europe is one of the oldest regions and new features are available first there.


| Criteria | West Europe | Germany West Central | France Central | Sweden Central |
|----------|-------------:|----------------------:|----------------:|----------------:|
| Latency (ms) | 28 | 24 | 20 | 53 |
| Bsv2 quota | Granted (4) | Granted (4) | Refused | Refused |
| VM B2s_v2 Linux (USD/h) | 0.096 | 0.096 | Not measured | Not measured |
| App Service P1v3 Linux (USD/h) | 0.178 | 0.178 | Not measured | Not measured |

Prices in USD, retrieved from the Azure Retail Prices API on 2026-08-28. Latency measured from my workstation, indicative of relative ordering only.

## Consequences

**Positive**
- New features available sooner
- Low risk choice and reversible which is consistent with the exit-strategy and portability goals
- SKU quota already granted on West Europe

**Negative**
- Slightly higher latency than France Central and Germany West Central
- The maturity argument is qualitative, not measured

## More Information

- Provider support teams have administrative access, so the data could be processed outside of the EU (L9)
- Dependency on the US law from the provider (L9)
- The Bsv2 quota is 0 by default on a new subscription. A quota increase must be requested before deploying the benchmark VM (L5)
- Prices retrieved from the Azure Retail Prices API on 2026-08-28, in USD. Latency measured from my workstation, indicative of relative ordering only, not representative of end users in Luxembourg.
- Norway (EEA but outside the EU) would have been defensible under GDPR alone, it was excluded by a literal application of the EU criterion.