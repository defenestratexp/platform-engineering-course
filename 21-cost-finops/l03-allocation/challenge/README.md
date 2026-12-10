# l03 challenge: make the shared cluster's cost allocatable

**Type:** break/fix on the cluster, plus a computed answer. **Time:** 1.5-2 hours.
**Needs:** k3d `practice`, kubectl, Python 3 (for `verify.sh`).

## The ticket

From the finance business partner for engineering:

> We switched on cost allocation for the shop cluster last month and the report is
> useless. Half the cost is "unallocated", catalog shows up as two different teams,
> checkout shows as a team called "Checkout" that isn't in our cost centre list, and the
> numbers don't add up to the node pool on the bill. Please make the workloads reportable,
> sized from real usage, and send us next month's allocation for the pool using the policy
> below, so we can check it against the bill.

Allocation policy (agreed between finance and the platform team):

- A pod's cost is its **effective requests** (larger of the sum of its containers and its
  largest init container, per resource) priced with `data/pricing.json`, for a month of
  `hours_per_month` hours.
- A team's **direct cost** is the sum over its pods (by the pod's `team` label).
- Workloads of teams that are not product teams (`product_team` = `no` in the CMDB) are
  **shared**: their direct cost is split across the product teams in proportion to each
  product team's direct cost.
- **Idle** capacity (the node pool's cost minus every pod's cost) is charged to `platform`,
  which owns the cluster.

## Setup

```bash
./setup.sh      # deploys the workloads into m21-l03-shop, m21-l03-search, m21-l03-shared
```

`data/` (read-only):

| File | What it is |
|---|---|
| `cmdb.csv` | each app (`app.kubernetes.io/name`), its owning team, cost centre, and whether that team is a product team |
| `usage.csv` | 30-day p95 CPU (millicores) and memory (MiB) per container and init container |
| `pricing.json` | illustrative prices per vCPU-hour and GiB-hour, and the node pool these workloads run on |

## Done when

`./verify.sh` prints PASS. It checks:

1. The five Deployments still exist with their original replica counts, fully rolled out,
   with their original containers.
2. Every running pod carries `team` and `cost-center` labels exactly as the CMDB says.
3. Every container and init container requests `cpu` and `memory`, each at least its p95
   from `usage.csv` and at most 1.5 times it.
4. `work/allocation.json` matches the allocation of the pool, computed from the requests
   live in the cluster when `verify.sh` runs:

```json
{
  "teams": {"checkout": 0.0, "catalog": 0.0, "search": 0.0, "platform": 0.0},
  "idle_usd": 0.0,
  "total_usd": 0.0
}
```

`teams` holds each product team's fully loaded monthly cost and `platform`'s (its idle
charge); `total_usd` is the node pool's monthly cost, and the teams add up to it. Each
value within $0.02.

## Rules

- No AI assistance. The tutorial, the data and the Kubernetes docs are your references.
- Change the workloads with `kubectl` (edit, patch, apply your own manifests): don't
  delete and recreate the namespaces, and don't edit `manifests/`.
- Compute the allocation from what is in the cluster, not from what you meant to apply.
  If you change a request after writing `allocation.json`, recompute.
- Don't edit `verify.sh` or `data/`.

## Clean up

```bash
./teardown.sh   # deletes the three namespaces; work/ is kept
```
