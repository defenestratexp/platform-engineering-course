# orders-db connections high

Owner: see service-catalog.yaml. Last reviewed: 2026-09.

## Diagnose

1. Open the service dashboard and confirm the alert against the raw metric.
2. Check recent deploys and infrastructure changes in the last two hours.
3. List connections by client: look for a deploy that raised pool sizes.

## Mitigate

1. Scale down the noisiest client's pool, or restart Pods holding idle connections.
2. If the cause is a recent change, roll it back through Git and watch the metric recover.
3. Escalate to the owning team's on-call if not mitigated in 30 minutes.
