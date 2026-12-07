# Kubernetes: pod flaps Ready then NotReady under load

**Budget:** ~35m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [05 Kubernetes core](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

Alert thread, 16:20:

> pricing-api keeps dropping in and out of the Service — it goes NotReady for a few
> seconds, comes back, drops again. It's worse during the afternoon peak and it has
> started restarting too. The app's own logs show no errors and `/healthz` returns
> "ok" instantly whenever I curl it by hand. Someone suggested we just give it more
> CPU.

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-b4`. The manifests are in
`manifests/`; fix it however you would in real life (`kubectl edit`, or edit the files and
`kubectl apply -f manifests/`). The `storefront-traffic` deployment is real customer load:
it stays at 4 replicas.

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

`verify.sh` watches the pod for about a minute under load, so give it time.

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
