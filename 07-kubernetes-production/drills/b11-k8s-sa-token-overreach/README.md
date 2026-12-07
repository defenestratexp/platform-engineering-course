# Kubernetes: the pentest got every Secret from the storefront

**Budget:** ~35m  ·  **Needs:** k3d `practice` cluster, kubectl, jq
**Module:** [07 Running Kubernetes in production](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

Finding PT-2026-07 from last week's external penetration test, severity **critical**,
assigned to the platform team:

> Using a command-injection bug in the storefront (fixed separately), we obtained a
> shell in a storefront pod in `drill-b11`. From that shell, with no further exploits,
> we read the `payments-db` Secret in `drill-b11-payments` and listed Secrets across the
> cluster. We were also able to create RoleBindings. The application bug is out of
> scope for this finding; the access available from the pod is the finding.

The engineering manager, underneath it:

> Fix this properly. The one thing that can't break is deploy-bot: it ships the
> storefront releases, and we have a release going out on Thursday. Last time someone
> "tightened" its permissions the pipeline was down for a day.

**Requirements:** deploy-bot keeps running as the `deployer` ServiceAccount and keeps
doing its job: rolling storefront to the release recorded in the `release` ConfigMap.
Everything else that identity, or anything in a storefront pod, could do is in scope to
remove. The storefront keeps serving.

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespaces `drill-b11` and
`drill-b11-payments`. The manifests are in `manifests/`; fix it however you would in real
life (`kubectl edit`, or edit the files and `kubectl apply -f manifests/`). Note that
`kubectl apply` never deletes anything you remove from a file. To run deploy-bot now
instead of waiting for the schedule:

```bash
kubectl -n drill-b11 create job --from=cronjob/deploy-bot deploy-bot-manual-$(date +%s)
```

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

`verify.sh` prints PASS **and** you can name every grant the pentester's shell was
using, and how you found each one.

## Cleanup

```bash
./teardown.sh
```
