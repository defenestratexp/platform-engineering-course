# l03 challenge: the nightly report dies every night, and its heap is tiny

**Type:** break/fix plus diagnosis. **Time:** 30-45 minutes. **Needs:** k3d cluster
`practice` (`kubectl` context `k3d-practice`), `jq`, `python3`. Everything lives in
namespace `m22-l03`.

## The ticket

> **DATA-412** · Priority: high
>
> `nightly-report` has failed every night this week. The pod restarts a few times and the
> Job gives up. The logs stop partway through "spilled NN MB" with no error. Our profiler
> says the process holds about 40 MB, and the limit is 128 MB, so we think the node is
> evicting us. Can platform raise our limit to 512 MB?
>
> Platform's reply: the memory tier for this namespace is 128 MB per container
> (LimitRange `m22-l03-tier`), and it stays. Show us what is using the memory, then make the
> report fit.

## Setup

```bash
./setup.sh
kubectl --context k3d-practice -n m22-l03 get pods -w
```

The Job and its code are in `manifests/`. Each attempt runs for about 20 seconds before it
dies, so to look inside a running container you need to be quick (or watch the next restart):
`kubectl exec` into it and read `/sys/fs/cgroup/`.

## Contract: `work/answers.json`

```json
{
  "termination_reason": "the reason Kubernetes records for the report container's last termination",
  "memory_stat_counter": "the memory.stat key (one word) that grows with the scratch data and pushes the container over its limit"
}
```

## Done when

- `work/answers.json` is right.
- The Job `nightly-report` in `m22-l03` completes, with its pod succeeding **first time**
  (no restarts, no OOM kill), doing the full 160 MB of scratch work (`SCRATCH_MB` stays 160),
  under a memory limit the LimitRange allows.
- `./verify.sh` prints PASS. A Job's pod template can't be edited in place: delete the Job
  and create it again with your change.

## Rules

- No AI assistance.
- Collect the evidence first, while it's failing: `memory.stat` and `memory.events` from
  inside the container, the pod's status. Write it in `MY-NOTES.md` before you change anything.
- Don't change the LimitRange, `report.py`, or `SCRATCH_MB`.

## Clean up

```bash
./teardown.sh
```
