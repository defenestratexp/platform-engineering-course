# order-events backlog

Owner: see service-catalog.yaml. Last reviewed: 2026-09.

## Diagnose

1. Open the service dashboard and confirm the alert against the raw metric.
2. Check recent deploys and infrastructure changes in the last two hours.
3. Check consumer Pods (ledger, notifier) are Ready and not throttled.

## Mitigate

1. Scale the slow consumer; check its HPA is not at maxReplicas.
2. If the cause is a recent change, roll it back through Git and watch the metric recover.
3. Escalate to the owning team's on-call if not mitigated in 30 minutes.
