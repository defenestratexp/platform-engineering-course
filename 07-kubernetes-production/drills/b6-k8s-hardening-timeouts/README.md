# Kubernetes: everything times out after the hardening PR

**Budget:** ~30m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [07 Running Kubernetes in production](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

Incident channel, 09:12, the morning after the SEC-412 hardening PR merged:

> The storefront is showing "inventory unavailable" on every page. inventory itself is
> fine: both pods are Ready, nothing in its logs, and `kubectl port-forward` to it
> works from my laptop. The only change last night was the security team's PR. They
> say their policies are correct and we should look at our app. Rolling the PR back
> is the fallback, but the auditors want it in place by Friday.

**Requirements:** the hardening stays. Everything in `drill-b6` is denied by default;
inventory accepts traffic only from web; web can reach only what it needs. The ledger
team's namespace `drill-b6-ledger` must stay unable to reach inventory, and vice versa.

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespaces `drill-b6` and `drill-b6-ledger`.
The manifests are in `manifests/`; fix it however you would in real life (`kubectl edit`,
or edit the files and `kubectl apply -f manifests/`).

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

`verify.sh` prints PASS **and** you can state *both* causes in one sentence each.

## Cleanup

```bash
./teardown.sh
```
