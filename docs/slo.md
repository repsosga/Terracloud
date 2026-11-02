# Service level objective: platform availability

Last measured: 2026-11-02

## Purpose

This document defines the availability objective of the Lumina Pay platform, how it is measured, and what the team does when the objective is at risk. It covers roadmap item L6 "explicit SLO, written, with an associated error budget".

## Definitions

| Term | Meaning for TerraCloud |
|---|---|
| **SLI** (service level indicator) | What is measured: the proportion of 5-minute periods during which the platform answered the availability test |
| **SLO** (service level objective) | The internal target: 99 % over 28 rolling days, during the service window |
| **SLA** (service level agreement) | A contractual commitment to clients. None is defined; if one were, it would be set below the SLO to keep a margin |
| **Error budget** | The unavailability allowed by the SLO: 100 % − 99 % = 1 % of the service window |

## The objective

> The Lumina Pay platform targets an availability of **99 %** during the service window, **Monday to Friday, 09:00 to 20:00, Europe/Luxembourg time**, measured over **28 rolling days**. Planned downtime outside the service window is excluded.

The service window derives from the business context: the platform serves European businesses during working hours, and does not need to be available around the clock.

28 rolling days contain four full weeks, so every period holds the same number of working days and the result is not skewed by the calendar.

### Error budget

| Item | Value |
|---|---|
| Service window per period | 20 working days × 11 hours = 220 hours = 13,200 minutes |
| Error budget (1 %) | **132 minutes** per 28-day period |

### Error budget policy

| Budget consumed | Action |
|---|---|
| Less than 50 % | Normal operation: deployments proceed |
| 50 % or more | Reliability review: identify the causes of the consumed budget before the next risky change |
| 100 % (budget exhausted) | **Freeze non-urgent deployments** and give priority to reliability work until the budget recovers. Security fixes remain allowed |

## How availability is measured

### Signal

The availability test `avtest-lp-tc-d-gwc-health-001` calls `https://<web app>/health` every 5 minutes from five European locations (West Europe, North Europe, France Central, UK South, UK West), with retries, TLS certificate validation and an expected status code of `200`. Results are stored in the `AppAvailabilityResults` table of the Log Analytics workspace `log-lp-tc-d-gwc-001`.

An external test is used because server-side telemetry cannot see a total outage: a stopped application sends no telemetry, and its error rate would show 0 % on zero requests.

### Rule: when is the platform down?

Time is cut into 5-minute periods. A period is **down** when **3 or more of the 5 locations** failed during that period, and **up** otherwise.

This is the same rule as the availability alert `alert-lp-tc-d-gwc-health-001`. The SLO and the alert therefore call the same thing an outage: the team never sees the budget being consumed while the alert says that everything is fine, or the opposite. A transient failure on a single test location is neither alerted on nor counted.

### SLO query

```kusto
let slo_target = 99.0;
let bucket_minutes = 5;
AppAvailabilityResults
| where TimeGenerated > ago(28d)
| summarize failed_locations = dcountif(Location, Success == false)
    by bucket = bin(TimeGenerated, 5m)
| extend is_up = failed_locations < 3
| summarize total_buckets = count(), up_buckets = countif(is_up)
| extend availability_pct = round(100.0 * up_buckets / total_buckets, 2),
         budget_minutes   = round(total_buckets * bucket_minutes * (100.0 - slo_target) / 100.0, 1),
         consumed_minutes = (total_buckets - up_buckets) * bucket_minutes
| extend remaining_budget_pct = round(100.0 * (budget_minutes - consumed_minutes) / budget_minutes, 1)
```

From a shell, wrap the query in single quotes: in double quotes, bash interprets `!` (history expansion) and silently breaks filters such as `!in`.

## Secondary indicators

These indicators describe how the platform answers. They are monitored but are not part of the SLO.

| Indicator | Definition |
|---|---|
| Server error rate | Proportion of requests answered with `5xx`, platform probes excluded |
| Response time | 95th percentile of `DurationMs` in `AppRequests` |
| Client errors | `4xx` responses, watched separately: a sudden increase can reveal a broken route or an authentication misconfiguration, but they are not service errors |

```kusto
AppRequests
| where TimeGenerated > ago(24h)
| where Name !in ("GET /robots933456.txt", "GET /")
| summarize
    total = count(),
    server_errors = countif(toint(ResultCode) >= 500),
    p95_ms = percentile(DurationMs, 95)
| extend error_rate_pct = round(100.0 * server_errors / total, 2)
```

`GET /robots933456.txt` is sent by App Service when a container starts, and `GET /` by Always On. The application has no `/` route; if one is added, Always On must be filtered by user agent instead of path.

## Measurement in the project (2026-11-02)

### Outage test

The application was stopped deliberately with `az webapp stop`, then restarted.

| Event | Time (UTC) | Delay |
|---|---|---|
| Application stopped | 01:14:19 | |
| Availability alert fired, severity 1 | 01:19:22 | Detection: 5 min 03 s |
| Application restarted, `/health` returns `200` | 01:23:12 | Real unavailability: 8 min 53 s |
| Alert resolved | 01:30:21 | Return to normal observed: 7 min 09 s |

The "Resolved" notification arrives several minutes after the service is back. To confirm that the service has recovered, run `scripts/smoke-test.sh` rather than waiting for the notification.

### SLO result over the session

| Measure | Value |
|---|---|
| 5-minute periods measured | 8 (40 minutes) |
| Periods up | 6 |
| Availability | 75 % |
| Error budget over the period | 0.4 minute |
| Budget consumed | 10 minutes |
| Remaining budget | −2,400 % |

Over such a short period, a single outage dominates the result: the budget for 40 minutes is only 24 seconds. Over a full 28-day period, the same 10 minutes would consume about 7.6 % of the 132-minute budget. Under the error budget policy, this result would freeze deployments.

### Secondary indicators over the session

| Measure | Value |
|---|---|
| Client requests (probes excluded) | 43 |
| Server errors | 0 |
| Response time, 95th percentile | 12 ms |

## Limitations

- **The SLO has not been measured over a full 28-day period.** The development environment is ephemeral for budget reasons; the measurement and alerting mechanism was demonstrated over the project sessions.
- **The project measurement window differs from the service window.** Sessions mostly took place in the evening; the availability test only exists while the ephemeral layer is up, which simulates the service window.
- **Resolution of 5 minutes.** Each period is entirely up or down: the 8 min 53 s outage counts as 10 minutes, and an outage shorter than 5 minutes may be counted as 5 minutes or missed. A finer resolution requires more frequent tests, at a proportional cost.
- **`/health` has no external dependency.** The SLI measures that the application process answers, not that every downstream service works. Its 12 ms response time says nothing about the latency of a real payment operation.
- **Single App Service instance, no deployment slots.** Every deployment and platform maintenance restarts the only instance.
- **Platform ceiling.** The SLO cannot exceed the availability committed by Microsoft for App Service, to be checked in the official SLA document.

## Production target (not deployed)

- Exclude probes (`/health`, the App Service health check, availability tests) from request telemetry with `OTEL_PYTHON_FASTAPI_EXCLUDED_URLS`.
- Add a latency SLO measured on business endpoints.
- Alert on the error budget burn rate rather than on single failures.
- Run the SLO query on a schedule and publish the remaining budget to the team.

## References

- ADR-0013: security alerting
- ADR-0014: operational observability
