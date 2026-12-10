# 21 Cloud cost and FinOps

Reading a cloud bill, allocating it to owners, paying less per unit and using fewer units,
and running all of it as a routine. GCP and GKE first, with the AWS equivalent in every
lesson. *(Storment & Fuller; Bachlmayr et al.; Korbacher et al.; Orr)*

The goal of the module is one conversation: "the bill went up; why, who owns it, and what do
we change?" l01 sets up the operating model (who owns usage and who owns rate, shared costs,
showback, unit cost). l02 reads the billing export to find what changed, l03 makes a shared
cluster's cost allocatable, l04 and l05 work the two levers (rate: commitments, sustained
use, Spot; usage: rightsizing, packing, idle resources and hidden lines), and l06 keeps the
problems from coming back with budgets, anomaly alerts, admission guardrails and a monthly
review. Everything runs locally: the billing data is synthetic and the cluster is k3d
`practice`. Prices in the exercises are illustrative, never a provider's current list price.

It builds on [09 l04 Multi-region clusters, fleets and cost](../09-managed-kubernetes-cloud/l04-multi-region-and-fleet/)
(the cost levers in brief, GKE cost allocation) and
[15 l04 Anti-patterns, technical debt and cost](../15-platform-engineering/l04-anti-patterns-and-tech-debt/)
(waste from requests vs usage), and doesn't repeat them.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [The FinOps model: inform, optimize, operate; usage vs rate ownership; shared costs; showback and chargeback; unit economics](l01-finops-model/) | build: a fully loaded showback with unit costs, and a verdict on which teams got less efficient | python3 |
| l02 | [Reading the bill: the BigQuery billing export, credits, list vs gross vs net, "what changed this month?"](l02-reading-the-bill/) | investigation: explain a 20% jump in a synthetic billing export: totals, credits, the two causes, their owners, the unattributable spend | python3 (SQLite 3.38+); `sqlite3` CLI optional |
| l03 | [Allocation: projects and labels, label hygiene, requests vs usage, idle capacity, who pays for a shared cluster](l03-allocation/) | break/fix: label and right-size a shared cluster's workloads from a CMDB and usage data, then allocate the node pool to the dollar | k3d `practice`, kubectl, python3 |
| l04 | [Rate optimization: resource- and spend-based CUDs, sustained use, Spot, coverage and utilization, when not to commit](l04-rate-optimization/) | analysis: review an expiring commitment and size the next round for three fleets from hourly usage | python3 |
| l05 | [Usage optimization: rightsizing from utilization, bin-packing and the autoscaler, idle resources, load balancers, egress and log volume](l05-usage-optimization/) | break/fix: get a namespace from several hundred dollars a month to under $45 without breaking it | k3d `practice`, kubectl, python3 |
| l06 | [Operating it: budgets and forecasts, anomaly detection, admission and org-policy guardrails, cost in design reviews, the monthly review](l06-operating-finops/) | build: a ValidatingAdmissionPolicy cost guardrail graded by 20 admission checks, plus December's budget and anomaly alerts | k3d `practice` (Kubernetes 1.30+), kubectl, python3 |

Order: l01 first. l02 before l04 (commitments in the billing data). l03 before l05 (requests
and allocation). l06 last; it uses everything before it.

## Prerequisites

- [05 Kubernetes core](../05-kubernetes-core/) (requests, limits, QoS) and
  [09 Managed Kubernetes and cloud](../09-managed-kubernetes-cloud/) (GKE node pools,
  Autopilot, the cost levers in brief).
- Basic SQL for l02 (SELECT, GROUP BY, CASE, a join); the lesson covers the JSON parts.
- [12 Observability](../12-observability/) helps for l05 and l06 (percentiles, alert design).
