# Select the primary Azure region for TerraCloud

- Status: accepted
- Date: 2026-08-28
- Last reviewed: 2026-09-28

## Context and problem statement

Lumina Pay is a regulated payment institution that enables its clients to initiate cross-border transfers. As it is a financial company, Lumina Pay must comply with the DORA regulation and CSSF 22/806 circular requirements.

The company's infrastructure follows an Infrastructure as Code approach, and Azure is the selected cloud provider. A primary Azure region must be selected to host the workload. The decision relies on several criteria such as latency, service availability, usage cost, data residency and the actual deployability of the target services and SKUs on the subscription.

The target workload runs on an App Service Plan (P1v3, PaaS production) with a comparative IaaS benchmark on a B2s_v2 VM.

## Decision Drivers

**Eliminatory**
- EU data residency
- Availability of a paired region
- Target workload and required SKUs must be deployable on the subscription

**Trade-off**
- Low latency to Luxembourg/end users
- Compute cost
- Availability of targeted services
- Region maturity

## Considered Options

From all European Azure regions, the initial eliminatory criteria (EU residency and paired region) narrowed down the options to five serious candidates: France Central, West Europe, Sweden Central, Germany West Central and North Europe.

After checking the availability of the target SKUs on these regions, North Europe was eliminated because the target VM SKU was not deployable on the subscription.

France Central and Sweden Central were also eliminated after Bsv2 quota requests were rejected.

This left West Europe and Germany West Central as the two final candidates.

| Criteria | West Europe | Germany West Central | France Central | Sweden Central |
|----------|-------------:|----------------------:|----------------:|----------------:|
| Latency (ms) | 28 | 24 | 20 | 53 |
| Bsv2 quota | Granted (4) | Granted (4) | Refused | Refused |
| VM B2s_v2 Linux (USD/h) | 0.096 | 0.096 | Not measured | Not measured |
| App Service P1v3 Linux (USD/h) | 0.178 | 0.178 | Not measured | Not measured |

Prices in USD, retrieved from the Azure Retail Prices API on 2026-08-28. Latency was measured from my workstation and is indicative of relative ordering only.

## Decision outcome

Initial decision: West Europe was selected as the primary Azure region.

At the time of the initial decision, West Europe and Germany West Central were equivalent on the main objective criteria: identical measured compute and App Service prices, comparable service availability, granted Bsv2 quota, and a latency difference within measurement noise.

West Europe was selected as the final tie-break because of its greater region maturity.

The decision was reassessed on 2026-09-28 after Azure reported that West Europe was not accepting new deployments for this subscription. Germany West Central remained available and the target `Standard_B2s_v2` VM size was confirmed as deployable.

Revised decision: Germany West Central becomes the primary Azure region for TerraCloud.

The deployability constraint overrides the previous qualitative maturity advantage of West Europe.

## Consequences

**Positive**
- The target `Standard_B2s_v2` VM size is deployable in Germany West Central.
- The Bsv2 quota is already granted for the subscription.
- Germany West Central remains within the EU and satisfies the original residency requirement.
- Previously measured compute and App Service prices were equivalent to West Europe.
- The decision remains reversible and consistent with the project's exit-strategy and portability goals.

**Negative**
- Existing Terraform code, naming conventions and Azure Policy rules referencing West Europe must be updated.
- Existing resource names containing the `weu` region code may need to be replaced when resources are recreated.
- The previous region-maturity advantage of West Europe is no longer part of the selected option.
- The decision depends partly on current subscription-level regional availability, which may change over time.

## More Information

- West Europe was initially selected because it was equivalent to Germany West Central on the measured objective criteria, with region maturity used as the final tie-break.
- On 2026-09-28, Azure reported that West Europe was not accepting new deployments for this subscription.
- On the same date, Germany West Central was verified as available for the subscription and the target `Standard_B2s_v2` VM size was selectable.
- Provider support teams have administrative access, so data could potentially be processed outside of the EU (L9).
- Dependency on US law through the cloud provider remains a third-party risk topic to address in L9.
- The Bsv2 quota is 0 by default on a new subscription. A quota increase must be requested before deploying the benchmark VM (L5).
- Prices were retrieved from the Azure Retail Prices API on 2026-08-28, in USD.
- Latency was measured from my workstation and is indicative of relative ordering only, not representative of end users in Luxembourg.
- Norway (EEA but outside the EU) would have been defensible under GDPR alone; it was excluded by a literal application of the EU criterion.