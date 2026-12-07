# Kubernetes: the bot gets 403 after a namespace move

**Budget:** ~25m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [07 Running Kubernetes in production](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

From the release-engineering channel, 10:41:

> release-bot stopped posting to #releases when we moved it out of `default` and into
> its own namespace. Its logs are nothing but 403s. I don't get it: the Role grants it
> read on deployments, it's right there in the YAML, and the RoleBinding is applied.
> Someone suggested binding it to `cluster-admin` so we can stop thinking about it.
> Can we get it working before the 14:00 release train, without doing that?

**Requirements:** release-bot keeps running as its own `release-bot` ServiceAccount, and it
gets only what it needs: read access to deployments in its own namespace. No write access,
no Secrets, nothing outside `drill-b5`.

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-b5`. The manifests are in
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

`verify.sh` prints PASS **and** you can state *both* causes in one sentence each.

## Cleanup

```bash
./teardown.sh
```
