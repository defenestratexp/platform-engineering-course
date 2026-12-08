# l04 challenge: capacity for the payments namespace

**Type:** break/fix to a contract. **Time:** 45-75 minutes (verify alone takes about 4-5
minutes). **Needs:** k3d cluster `practice` (`kubectl` context `k3d-practice`) with
metrics-server (k3s ships it), `jq`. Namespace `m07-l04`, plus cluster-scoped
PriorityClasses named `m07-l04-*`.

## The ticket

> **CAP-131** · Priority: high
>
> Three problems in the payments namespace, all found during last week's game day:
>
> - **api** didn't scale at all under the load test. Its HPA has said `<unknown>` since it
>   was created. When we "fixed" that by hand in staging, replicas went 2 → 6 → 2 → 5 → 2
>   all afternoon.
> - **ledger** is tier 1. During the game day's node drain it blocked the drain for 40
>   minutes, and during the memory-pressure test it was evicted before the batch workers.
>   Both are wrong: drains must proceed, one ledger pod at a time, and ledger must be the
>   last thing to go.
> - **batch** runs with no requests or limits at all. Platform policy is that batch work
>   is capped as a class: whatever runs at batch priority shares a fixed budget, however
>   many workers someone starts.

## Setup

```bash
./setup.sh
```

The manifests are copied to `work/` and applied. Edit them there and apply. Watch the HPA
with `kubectl -n m07-l04 get hpa -w` and `kubectl -n m07-l04 describe hpa api`.

## The contract

**api**

- Has one HPA (`autoscaling/v2`) with `minReplicas` at least 2 and `maxReplicas` at most 6.
- Under the verifier's load (three clients hammering `http://api/cgi-bin/work` for 150 s),
  scales to **3 or more** replicas, and **never scales in while the load is running**.
- Does **not** scale in during the first 60 s after the load stops.

**ledger**

- 2 replicas, QoS class **Guaranteed**.
- Runs at a higher priority than everything else in the namespace.
- Through the Eviction API (what `kubectl drain` and node upgrades use), **one** ledger pod
  may be evicted at a time; a second eviction while the first is being replaced is refused.

**batch**

- 4 replicas, none of them BestEffort.
- Runs at a priority **below 0** (the default) and below api, and **never preempts** other
  pods (`preemptionPolicy: Never`).
- Every pod at batch's priority class, together, is capped at **1 CPU and 1Gi** of limits:
  a new pod at that priority asking for a 1-CPU or a 1Gi limit is refused at admission,
  while a small one is admitted. The cap must not affect pods at other priorities.

## Done when

`./verify.sh` prints PASS. It checks the state first (priorities, QoS, dry-run creates
against the batch cap, the HPA's bounds), then evicts ledger pods as a drain would, then
runs the load test. The load test only runs once the earlier checks pass.

## Rules

- No AI assistance. Evidence first: `kubectl describe hpa`, `kubectl top pods`, events,
  `kubectl get pods -o custom-columns=...` for priority and QoS.
- Don't change what the programs do. Change how they're resourced, prioritised and scaled.
- PriorityClasses are cluster-scoped: name them `m07-l04-...`, label them
  `course: platform-engineering`, and **never set `globalDefault: true`** (it would change
  every new pod in the cluster).
- Write down in `MY-NOTES.md` why each number is the number it is.

## Clean up

```bash
./teardown.sh
```

It deletes the namespace and every `m07-l04-*` PriorityClass. It leaves `work/` alone.
