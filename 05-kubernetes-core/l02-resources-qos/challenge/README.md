# l02 challenge: the ledger stack won't settle

**Type:** break/fix. **Time:** 30-50 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`), `jq`. Everything lives in namespace `m05-l02`.

## The ticket

> **LEDG-215** · Priority: high
>
> Since we moved the ledger stack into its own namespace:
>
> - `api` restarts constantly. Its logs just say "loading account cache" and then start
>   over. No stack trace.
> - `indexer` never goes Ready and gets restarted about every 40 seconds. On a laptop it
>   builds its index in a couple of seconds.
> - `batch` is fine.
>
> Someone tried "just give everything more" and the deploy hung, so they rolled it back.
> Platform rules for this namespace: `api` is a tier-1 service and must run as
> **Guaranteed** QoS; every container keeps a memory limit; the quota and defaults that the
> platform team applied (`m05-l02-quota`, `m05-l02-defaults`) stay exactly as they are.
> `indexer` must be Ready within **30 seconds** of starting. `batch` is low priority, but
> it must keep its 2 replicas running.

## Setup

```bash
./setup.sh
```

The workloads are in `manifests/ledger.yaml`; the namespace policy is in
`manifests/policy.yaml` (read it, don't change it). Give the symptoms a minute or two to
appear.

## Done when

- `api` (2 replicas), `indexer` (1) and `batch` (2) are fully rolled out and Ready.
- `api` Pods are QoS class `Guaranteed`.
- `indexer` becomes Ready within 30 s of its container starting.
- No container restarts and no Pod is replaced during a 45-second watch, and none was
  OOM-killed.
- `m05-l02-quota` and `m05-l02-defaults` are unchanged.
- `./verify.sh` prints PASS (it takes about a minute).

## Rules

- No AI assistance. Evidence first: Pod status, events, the quota's `Used` column, and the
  cgroup files inside the containers.
- Don't change what the programs do (the cache size, the amount of start-up work). Change
  how they're resourced.
- Every number you set, write down in `MY-NOTES.md` why it's that number.

## Clean up

```bash
./teardown.sh
```
