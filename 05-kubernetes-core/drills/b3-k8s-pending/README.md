# Kubernetes: pod stuck Pending, no events for minutes

**Budget:** ~25m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [05 Kubernetes core](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

From the analytics lead, 14:03:

> The new report-builder deployment has been Pending for twenty minutes. The cluster is
> nearly idle — `kubectl top nodes` shows the nodes at about 10% CPU — so it can't be
> capacity. Is the scheduler broken? Do we need more nodes anyway?

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-b3`. The manifests are in
`manifests/`; fix it however you would in real life (`kubectl edit`, or edit the files and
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
