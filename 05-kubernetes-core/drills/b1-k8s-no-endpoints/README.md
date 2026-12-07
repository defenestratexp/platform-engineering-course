# Kubernetes: Service returns no route to host

**Budget:** ~30m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [05 Kubernetes core](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

Ticket from #checkout-oncall, 10:42:

> Checkout can't talk to orders-api since this morning. Every call fails before it even
> gets an HTTP response. But orders-api looks completely healthy — both pods are Running
> and Ready, no restarts, nothing in their logs. Is it the network? Should we restart the
> CNI?

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-b1`. The manifests are in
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
