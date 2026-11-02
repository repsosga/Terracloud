# Observe the PaaS workload with Application Insights and an ephemeral availability test

- Status: accepted
- Date: 2026-11-02

## Context and problem statement

L6 requires Application Insights on the PaaS workload, KQL queries for availability, error rate and response time, at least two alert rules tested with a real trigger, and an explicit SLO (99 % during the service window, `docs/slo.md`). ADR-0013 covers the security alerts; this ADR covers the operational observability of the application.

Several constraints shape the design:

- **No static credential.** The project relies only on identities; a telemetry connection string must not grant write access on its own.
- **Ephemeral compute.** The App Service Plan and the Web App are destroyed at the end of every session (ADR-0005). An availability check running while the application is intentionally off would raise false alerts and distort the SLO.
- **Total outages.** A stopped application sends no telemetry: server-side data alone cannot detect that the platform is down.
- **Shared workspace.** Application telemetry lands in `log-lp-tc-d-gwc-001`, which also holds the Key Vault audit logs (ADR-0012) and has a 3 GB daily cap.
- **Custom container.** The application runs in a custom container, for which App Service codeless auto-instrumentation is not available.
- **Budget.** About 100 EUR for the whole project.

DORA pillar 2 requires the ability to detect incidents; an availability SLO gives the team an objective criterion to classify an outage.

The problem is to decide how the application is instrumented, how availability is measured from outside, and how both fit the ephemeral compute model.

## Decision Drivers

**Eliminatory**
- Telemetry must be sent with an identity, not with a shared key or a connection string alone
- A total outage must be detected
- No alert or SLO consumption while the application is intentionally destroyed

**Trade-off**
- Cost
- Retention of the telemetry history across destroys
- Detection delay and measurement resolution
- Consistency between the SLO and the alert rule
- Protection of the audit logs sharing the same workspace
- Footprint of the dependencies added to the image

## Considered Options

- App Service platform metrics only (HTTP 5xx, health check status)
- Workspace-based Application Insights kept durable, application instrumented with the Azure Monitor OpenTelemetry distribution and its managed identity, availability test and alert in the ephemeral layer
- The same, with a durable availability test and alert
- Codeless auto-instrumentation of App Service

## Decision outcome

Chosen option: workspace-based Application Insights kept durable, application instrumented with the Azure Monitor OpenTelemetry distribution and its managed identity, availability test and alert in the ephemeral layer.

### Application Insights (durable)

- `appi-lp-tc-d-gwc-001`, linked to `log-lp-tc-d-gwc-001`: same retention, telemetry history kept after every destroy, no cost when idle.
- `local_authentication_disabled = true`: the connection string alone grants nothing; telemetry requires a Microsoft Entra ID token. A leaked connection string cannot be used to inject fake telemetry, distort the SLO, raise the bill or fill the workspace cap.
- `daily_data_cap_in_gb = 1`, below the 3 GB cap of the shared workspace: a logging loop in the application cannot consume the whole workspace cap and stop the Key Vault audit logs.

### Instrumentation

- The Azure Monitor OpenTelemetry distribution (`azure-monitor-opentelemetry` 1.8.11) instruments FastAPI; OpenTelemetry is an open standard, which supports the exit strategy (L9).
- The application authenticates with `ManagedIdentityCredential` and the explicit client ID of `id-lp-tc-d-gwc-001` (`AZURE_CLIENT_ID`), not with `DefaultAzureCredential`: the identity is set by the code, not by the environment. A stray `AZURE_CLIENT_SECRET` in the app settings cannot make the application switch silently to another identity with a static secret.
- `os.environ["AZURE_CLIENT_ID"]`: a missing client ID stops the application at startup. Telemetry export failures, on the other hand, do not stop the application.
- Telemetry is enabled only when `APPLICATIONINSIGHTS_CONNECTION_STRING` is set: locally, the application runs without telemetry. The image holds no environment-specific configuration.
- `id-lp-tc-d-gwc-001` holds `Monitoring Metrics Publisher` on Application Insights. The ABAC condition of the CI role allows this role for this principal only (ADR-0013).
- `/health` is not excluded from request telemetry: it is the only endpoint, and the App Service health check (about 60 requests per hour) provides synthetic traffic for the KQL queries at a negligible volume.

### Availability test and alert (ephemeral)

- `avtest-lp-tc-d-gwc-health-001`: standard test on `/health`, every 300 seconds, from 5 European locations, 30-second timeout, retries, TLS certificate check, expected status `200`.
- `alert-lp-tc-d-gwc-health-001`: metric alert firing when 3 of the 5 locations fail, evaluated every minute over 5 minutes, severity 1, automatic resolution.
- The threshold follows Microsoft guidance (at least 5 locations, threshold = locations − 2): a transient issue on one location raises nothing, and a failing test location cannot hide a real outage.
- Both resources reference the Web App and are destroyed with it: availability is only measured while the platform is meant to be up, which aligns the measurement with the service window.
- The SLO query uses the same rule as the alert (`docs/slo.md`).

### CI permissions

| Resource | Permissions | Reason |
|---|---|---|
| Application Insights | `components/read`, `/write`, `CurrentBillingFeatures/Read`, `/Write` | Durable: no delete. The daily cap is managed through a separate billing API |
| Availability test | `webtests/read`, `/write`, `/delete` | Ephemeral: the destroy must remove it |
| Availability alert | `metricAlerts/read`, `/write`, `/delete` | Ephemeral: the destroy must remove it |

`read` is always required to create a resource: the provider first checks that the resource does not already exist.

### Rejected options

Platform metrics alone were rejected because they give no request-level telemetry to investigate and do not measure availability as a client sees it.

A durable availability test was rejected because it would fail every night while the application is destroyed: dozens of false alerts per night, an SLO consumed by planned downtime, and a cost with nothing to measure.

Codeless auto-instrumentation was rejected because it is not available for custom containers.

## Consequences

**Positive**

- A total outage is detected from outside in about 5 minutes, with severity 1
- The SLO and the alert share a single definition of an outage
- No static credential: the telemetry path relies on the managed identity end to end
- Telemetry history survives every destroy of the ephemeral layer
- The audit logs keep headroom in the shared workspace
- Negligible cost: about 0.12 USD per 3-hour session for the availability test, telemetry within the free ingestion allowance

**Negative**

- Measurement resolution of 5 minutes: an outage shorter than 5 minutes may be counted as 5 minutes or missed
- `/health` has no external dependency: the SLI measures that the process answers, not the latency or the health of a real payment operation
- The distribution adds instrumentations the application does not use (Django, Flask, psycopg2) and a pre-release exporter (`azure-monitor-opentelemetry-exporter` 1.0.0b58): a larger attack surface, followed by Trivy
- `CurrentBillingFeatures/Write` lets a compromised CI identity raise the cap (cost) or lower it (blinding the telemetry); this is recorded in the Activity Log but not alerted on
- The guard alerts (ADR-0013) watch Activity Log alerts and action groups, not metric alerts: a compromised CI identity could disable the availability alert without being detected
- Azure created an "Application Insights Smart Detection" action group outside Terraform; it is kept and documented, not managed
- The "Resolved" notification arrives several minutes after the actual recovery
- The SLO has not been measured over a full 28-day period (`docs/slo.md`, limitations)

## More Information

- Evidence collected on 2026-10-31 and 2026-11-02 (times in UTC):

  | Observation | Result |
  |---|---|
  | Telemetry with local authentication disabled | Requests present in `AppRequests`: the managed identity path works end to end |
  | Platform noise | `GET /robots933456.txt` (container startup) and `GET /` (Always On) answered `404`; Application Insights marks them as failures, so they are excluded from the error rate |
  | Secondary indicators | 43 client requests, 0 server errors, 95th percentile at 12 ms |
  | Availability test | Results from the 5 locations, 100 % success before the outage test |
  | Outage test (`az webapp stop`) | Stopped at 01:14:19, alert at 01:19:22 (5 min 03 s), restarted at 01:23:12, resolved at 01:30:21 (7 min 09 s) |
  | SLO over the session | 8 periods, 6 up, 75 %, budget exceeded: expected over 40 minutes, see `docs/slo.md` |
  | Second plan after apply | No changes |
  | Smart Detection action group | Created by Azure on 2026-10-31 at 18:29:57 when Application Insights was created; detected by the guard alert `alert-lp-tc-d-gwc-guard-ag-001` |

- Standard web test execution priced at 0.000645 USD in Germany West Central (Azure Retail Prices API, service "Azure Monitor"); Application Insights ingestion is billed through the Log Analytics workspace (ADR-0012).
- Incident of 2026-10-31: the first apply crashed the azurerm provider (nil pointer dereference) right after creating Application Insights, because the CI lacked the billing permissions. The App Service Plan, the private endpoint and Application Insights were created in Azure but not recorded in the state. They were adopted through `import` blocks reviewed in a pull request and applied by the pipeline, then the import file was removed.
- Errors met while building this decision and worth remembering: `os.getenv[...]` instead of `os.environ[...]` (found by a local startup test with both variables set), `from fastapi import FastAPI` before `configure_azure_monitor` (silently disables instrumentation), a secret scan step targeting the image name of another workflow, and a missing `webtests/read` permission.
- Follow-up actions:
  - Write the incident notification runbook (DORA pillar 2), with one entry per alert.
  - Run `scripts/smoke-test.sh` automatically after each apply.
  - Add `Microsoft.Insights/metricAlerts/write` to the guard alerts.
  - Evaluate an alert on error budget burn rate.
  - In production: exclude probes from request telemetry and add a latency SLO on business endpoints.
- This decision must be revisited if:
  - the compute layer becomes durable, in which case the availability test and its alert move to the durable layer with a schedule matching the service window;
  - the application gains business endpoints and dependencies;
  - telemetry volume approaches the Application Insights daily cap.
- ADR-0005 defines the managed identity and the ephemeral compute layer.
- ADR-0012 defines the shared workspace and its cap.
- ADR-0013 defines the security alerts, the guard set and the ABAC condition.
