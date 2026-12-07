# Kubernetes: the rollout hangs and no new pods appear

**Budget:** ~25m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [05 Kubernetes core](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

From the deploy pipeline, then the release manager, 15:30:

> `kubectl rollout status deploy/checkout-api` timed out and the pipeline marked
> release 2.0 failed. The weird part: there are no new pods at all. Not crashing, not
> Pending, just not there. The three 1.9 pods are still serving. Someone wants to
> `rollout undo` and call it a day, but 2.0 carries the audit-log shipping compliance
> has been waiting on, so 2.0 has to go out today.

**Requirements:** release 2.0 is what ends up running: 3 replicas, each with its
`log-shipper` sidecar. The namespace's `compute` ResourceQuota is a platform guardrail;
it stays, with its limits unchanged.

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-b7`. The manifests are in
`manifests/`, and `previous-release/` is the 1.9 manifest the pipeline deployed before
this one. Fix it however you would in real life (`kubectl edit`, or edit the files and
`kubectl apply -f manifests/`).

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
