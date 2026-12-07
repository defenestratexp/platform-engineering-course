# Kubernetes: the status page vanished after the namespace baseline

**Budget:** ~30m  ·  **Needs:** k3d `practice` cluster, kubectl, jq
**Module:** [07 Running Kubernetes in production](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

Platform on-call channel, 08:57:

> status-web has been down since the security team rolled their namespace baseline
> (SEC-431) last night. The uptime checker in the same namespace is running fine and
> logging DOWN every five seconds. `kubectl get deploy` shows status-web at 0/3, and
> there are no status-web pods at all: nothing crashing, nothing Pending, just nothing.
> Security says the baseline is mandatory for every app namespace and they won't make
> an exception for us. Can someone get the status page back before customers notice?

**Requirements:** the SEC-431 baseline stays exactly as strict as security set it, with
no exemptions and no "turn it off, deploy, turn it back on". status-web serves the same
page, through its `status-web` Service on port 80, with all 3 replicas. You may change
anything about how status-web itself is built and run.

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-b10`. The manifests are in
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

`verify.sh` prints PASS **and** you can list every reason the old pod spec was refused,
and say which of your changes answers each one.

## Cleanup

```bash
./teardown.sh
```
