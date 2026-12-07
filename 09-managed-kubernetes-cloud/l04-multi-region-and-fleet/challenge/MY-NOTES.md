# l04 notes

## The ApplicationSet: each problem, and how the controller would have shown it

| Problem | What Argo CD would show (ApplicationSet status/conditions, Applications) | Fix |
|---|---|---|

## The rollout order I ended up with, and why each step is safe

## Failover: the arithmetic per cluster

| Lost cluster | Its peak | Target | Target's peak + lost peak vs. its max | Residency OK? |
|---|---|---|---|---|

## What the failover table doesn't cover (quota, IPs, data replication, DNS/LB), and how I'd drill it

## Spot and commitments: my reasoning for each node pool, and for the commitment level
