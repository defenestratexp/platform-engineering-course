# Kubernetes API errors

Owner: see service-catalog.yaml. Last reviewed: 2026-09.

## Diagnose

1. Open the service dashboard and confirm the alert against the raw metric.
2. Check recent deploys and infrastructure changes in the last two hours.
3. Check the managed control plane's status page and API request latency by verb.

## Mitigate

1. Find and pause any controller hammering the API (look at request rate by user agent).
2. If the cause is a recent change, roll it back through Git and watch the metric recover.
3. Escalate to the owning team's on-call if not mitigated in 30 minutes.
