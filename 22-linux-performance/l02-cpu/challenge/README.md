# l02 challenge: quote is fast on a laptop and slow on the cluster

**Type:** break/fix, measured. **Time:** 45-60 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`), `jq`. Everything lives in namespace `m22-l02`.

## The ticket

> **PRICE-88** · Priority: high
>
> `quote` prices a basket in about 40 ms when we run it locally. On the cluster, at only a
> few requests per second, it takes anywhere from half a second to three seconds. The node
> dashboards show the nodes nearly idle, and our namespace quota is barely used. We already
> tried doubling the replicas; it helped a bit, not enough. The SLO is **p99 ≤ 150 ms at 3
> requests per second**.
>
> Constraints from the platform team: keep at least **2 replicas** for availability; the
> namespace ResourceQuota `m22-l02-quota` stays as it is; and don't touch the pricing code
> or its `WORK_MS` (it does exactly the work it needs).

## Setup

```bash
./setup.sh
kubectl --context k3d-practice -n m22-l02 exec loadgen -- python3 /lg/loadgen.py http://quote/ 3 60
```

The second command is the measurement `verify.sh` uses: an open-loop client in the `loadgen`
Pod sending 3 requests per second and printing p50/p95/p99 in milliseconds. The manifests
are in `manifests/`.

## Done when

- `./verify.sh` prints PASS: 90 requests at 3/s, p99 ≤ 150 ms, no errors, every request
  still doing its full CPU work, at least 2 Ready replicas, the quota unchanged.
- `MY-NOTES.md` has the evidence from **before** your change: the numbers from `cpu.stat`
  that prove what was happening, and the arithmetic that predicts the latency you measured.

## Rules

- No AI assistance.
- Evidence before change. Write down a prediction of the p99 your change will give, and why,
  before you apply it. Then compare.
- Don't change `loadgen`, the quota, the pricing code or `WORK_MS`.

## Clean up

```bash
./teardown.sh
```
