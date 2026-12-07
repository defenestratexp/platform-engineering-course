# Kubernetes: the pod restarts and the logs say nothing

**Budget:** ~20m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [05 Kubernetes core](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

From the checkout team, 11:05:

> cache-warmer restarts every minute or so and checkout is getting cache misses. Its
> logs are clean: it says it's loading shards, and then the log just starts again from
> the top. No stack trace, no error. It can't be memory, we never put a memory limit on
> it, check the Deployment. We're about to add a liveness probe exemption or something.
> Has the node got a problem?

**Requirements:** the cache stays at the 96 MB product asked for, and the container
runs with a memory limit (every container on this platform must have one).

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-b8`. The manifests are in
`manifests/`; fix it however you would in real life (`kubectl edit`, `kubectl set`, or edit
the files and `kubectl apply -f manifests/`). `verify.sh` watches the pod for about a
minute, so give it time.

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

Keep notes in `MY-NOTES.md` as you go. That file is reviewed for *reasoning* —
`verify.sh` only grades the fix.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can state the cause in one sentence.

## Cleanup

```bash
./teardown.sh
```
