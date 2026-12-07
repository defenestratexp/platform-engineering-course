# Kubernetes: CrashLoopBackOff after a config change

**Budget:** ~30m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [05 Kubernetes core](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

Message from the payments team, 09:15:

> orders-worker has been crash-looping since the config change went out this morning.
> I tried `kubectl logs` to see why it's crashing but it shows nothing at all — not even
> the startup banner. Maybe the image is broken? Can we roll the image back?

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-b2`. The manifests are in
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
