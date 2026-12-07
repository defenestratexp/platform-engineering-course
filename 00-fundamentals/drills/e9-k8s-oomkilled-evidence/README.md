# Kubernetes: the month-end job keeps dying and "the node is out of memory"

**Budget:** ~30m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f04](../../f04-containers/)  ·  **Index:** [drills](../README.md)

## Symptom

From the billing team, 10:30:

> invoice-rollup has been restarting all morning and month-end is blocked. The logs
> just stop halfway through building the index, no error. We think the node is out of
> memory and evicting us, so we've asked for a bigger node. Platform says before they
> buy anything they want proof of what is killing it: the node, Kubernetes, or us.

**Requirements:** the full 160 MB rollup completes, still with a memory limit (every
container on this platform has one). And the proof platform asked for.

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-e9`. The manifests are in
`manifests/`. The cluster's nodes are the containers `k3d-practice-server-0` and
`k3d-practice-agent-0`; `docker exec -it <node> sh` puts you on a node.

## Your job

Collect the proof **before** you fix anything (the fix replaces the pod, and its
evidence goes with it). Put it in `evidence.txt` in this directory:

1. `kubectl`'s view of the container's last termination (reason and exit code);
2. the pod's `memory.events`, read from its cgroup on the node, with the path you read
   it from;
3. the kernel's own log line for the kill;
4. a line starting `Verdict: limit` or `Verdict: eviction`: was this the container's own
   memory limit, or the node running short and evicting the pod? Follow it with the
   evidence that decides it.

Then fix the workload so it completes, and run:

```bash
./verify.sh       # waits up to 3 minutes for the Job
```

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can say how an OOM kill, a node-pressure eviction and
a full disk each look in `kubectl describe pod`, and which one `memory.events` can tell
you about that `kubectl` can't.

## Cleanup

```bash
./teardown.sh
```
