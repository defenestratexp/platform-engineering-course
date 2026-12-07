# l04 challenge: Pending since the maintenance window

**Type:** break/fix. **Time:** 30-45 minutes. **Needs:** k3d cluster `practice` with two
nodes (`k3d cluster create practice --agents 1`), `jq`. Workloads live in namespace
`m05-l04`.

**This challenge changes the nodes.** `setup.sh` labels both nodes and taints one of them;
other workloads on the cluster can't schedule new Pods onto the tainted node until you run
`./teardown.sh`, which removes the labels and the taint. Don't skip the teardown.

## The ticket

> **PLAT-519** · Priority: medium
>
> The zone-a node went into maintenance this morning (it carries the
> `course.example.com/maintenance=true:NoSchedule` taint until the hardware team is done).
> Since then, in `m05-l04`:
>
> - `web` should be at 4 replicas but only 1 is running. The rest are Pending. The cluster
>   is nearly empty, so it isn't capacity.
> - `api` has never run at all. It's supposed to be on SSD nodes.
> - Security says `log-agent` logs are missing from the zone-a node. `kubectl get ds` says
>   it's fully available, so we think they're wrong.
>
> Node labels are set by the platform: `course.example.com/zone` (zone-a, zone-b) and
> `course.example.com/disk` (hdd, ssd).

## The rules the teams agreed

- **web**: 4 replicas. Keep its zone spread rule (topology spread on
  `course.example.com/zone`): it matters when zone-a comes back. It must **not** run on a
  node under maintenance.
- **api**: 2 replicas, only on `ssd` nodes. Its replicas should be on different nodes
  **when there is more than one ssd node**, so keep a rule that asks for that.
- **log-agent**: one Ready Pod on **every** node, maintenance or not.
- The node labels and the maintenance taint stay as they are.

## Setup

```bash
./setup.sh
```

Manifests: `manifests/workloads.yaml`.

## Done when

- All Pods in `m05-l04` are scheduled and Ready, none `Pending`.
- Placement follows the rules above.
- `./verify.sh` prints PASS.

## Rules

- No AI assistance. Read the `FailedScheduling` events and work out which filter rejected
  which node before you change anything. `kubectl explain` is your friend for field names
  (`kubectl explain pod.spec.topologySpreadConstraints`).
- Don't remove or change the taint or the node labels, and don't set `nodeName` by hand.
- For each workload, write in `MY-NOTES.md` the scheduler's message, the rule behind it,
  and why your change is the smallest correct one.

## Clean up

```bash
./teardown.sh     # deletes the namespace AND removes the node labels and taint
kubectl get nodes --show-labels | grep -c course.example.com    # expect 0
```
