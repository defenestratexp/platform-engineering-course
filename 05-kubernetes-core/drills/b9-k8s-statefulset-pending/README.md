# Kubernetes: the StatefulSet pod never starts, and edit refuses

**Budget:** ~25m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [05 Kubernetes core](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

From the ledger team, 13:50:

> We ported ledger-db from the production chart to the practice cluster and
> `ledger-db-0` has been Pending since this morning. I tried to fix the StatefulSet with
> `kubectl edit` and it refused to save. Someone suggested swapping the volume for an
> `emptyDir` so we can at least get it running for the demo.

**Requirements:** ledger-db keeps its data across pod restarts. `verify.sh` deletes the
pod and checks the data is still there.

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-b9`. The manifests are in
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
