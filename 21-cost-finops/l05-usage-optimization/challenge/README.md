# l05 challenge: get the storefront namespace under budget

**Type:** break/fix on the cluster. **Time:** 1.5-2 hours.
**Needs:** k3d `practice` with about 6 vCPU and 7 GiB of free requestable capacity, kubectl,
Python 3 (for `verify.sh`).

## The ticket

From the storefront team's engineering manager:

> Finance gave our namespace a budget of $45 a month from next month, and the platform
> team's cost report says we're at several hundred. I don't believe all of that is real, and
> I can't have the storefront go down to hit a number. Can you go through m21-l05 and get it
> under budget without breaking anything? Usage numbers for the last 30 days are attached.
> The ledger's data is the only copy, so be careful there.

## Setup

```bash
./setup.sh      # builds namespace m21-l05; takes about a minute
./verify.sh     # prints the cost breakdown, then fails
```

`data/` (read-only):

| File | What it is |
|---|---|
| `usage.csv` | per workload: requests served in 30 days, p95 CPU across all its replicas (millicores), p95 memory per pod (MiB), the minimum ready replicas it needs, notes |
| `pricing.json` | illustrative monthly prices, and the budget |

## How the namespace is costed

`verify.sh` computes the monthly cost from the live namespace, so it reflects whatever you
change:

- **Compute**: for every Deployment and StatefulSet, `replicas × (cpu request × vcpu price +
  memory request × GiB price)`, summed over its containers.
- **Disks**: every PersistentVolumeClaim in the namespace at its **requested** size, bound to
  a pod or not.
- **Load balancers**: one per Service of type `LoadBalancer`.
- **Logging**: the bytes all running pods write to their logs over 30 seconds, extrapolated
  to a month and priced per GiB ingested.

## Done when

`./verify.sh` prints PASS. It checks:

1. `web` answers through its Service, which stays type `LoadBalancer` (it is the
   internet-facing entry point), with at least 2 ready replicas.
2. `api` answers through its Service with at least 3 ready replicas, and the `ledger`
   answers with the data `setup.sh` wrote to its volume intact.
3. Every container of every workload that is still running requests `cpu` and `memory`;
   for the workloads in `usage.csv`, `cpu request × replicas` is at least the p95 total and
   the memory request at least the per-pod p95, and replicas are at least the minimum.
4. The monthly cost is at or under the budget in `pricing.json`.

## Rules

- No AI assistance. The tutorial, the data, and `kubectl explain` are your references.
- Change things with `kubectl` (scale, patch, edit, set env, delete). Don't touch
  `manifests/`, and don't delete and recreate the namespace.
- Before changing anything, write in `MY-NOTES.md` each cost item you think is waste, how
  much it costs, and how sure you are. Then change one thing at a time and re-run
  `./verify.sh` to see what each change was worth.
- Don't edit `verify.sh` or `data/`.

## Clean up

```bash
./teardown.sh   # deletes namespace m21-l05 and its volumes
```
