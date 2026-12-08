# Node pool CPU saturation

Owner: see service-catalog.yaml. Last reviewed: 2026-09.

## Diagnose

1. Open the service dashboard and confirm the alert against the raw metric.
2. Check recent deploys and infrastructure changes in the last two hours.
3. Find the workloads with the highest usage over request in the pool.

## Mitigate

1. Raise the pool's autoscaler maximum, or move the batch workloads to their own pool.
2. If the cause is a recent change, roll it back through Git and watch the metric recover.
3. Escalate to the owning team's on-call if not mitigated in 30 minutes.
