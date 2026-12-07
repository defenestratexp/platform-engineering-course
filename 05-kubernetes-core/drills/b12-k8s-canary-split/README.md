# Kubernetes: the canary that never sees a request

**Budget:** ~30m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [05 Kubernetes core](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## Symptom

From the release channel, 16:05:

> Release 2.4 went out as a canary an hour ago and the dashboard says it has served
> **zero** requests. The canary pods are Running and Ready, no restarts, nothing in their
> logs. We're supposed to let it take a small slice of production for an hour before we
> promote it, and the clock hasn't started. Someone suggested just pointing the Service at
> the canary, but that's not a canary, that's a deploy.

**Requirements:**

- Clients keep using the `web` Service; don't make them switch to anything new.
- `web-stable` (release 2.3) keeps its 4 replicas serving.
- `web-canary` (release 2.4) runs and takes real traffic through `web`, but **no more than
  a quarter of it**. About one request in five is the target.
- Keep the Deployment names.

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-b12`. The manifests are in
`manifests/`. The `loadgen` Deployment is the canary dashboard: it calls `http://web/`
continuously and logs a tally every 50 requests (`kubectl -n drill-b12 logs deploy/loadgen`).
Fix it however you would in real life (`kubectl edit`/`scale`, or edit the files and
`kubectl apply -f manifests/`).

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

Then, out loud: how would this same rollout look as **blue/green** instead of a canary,
and what would you change to send *exactly* 5% to the canary rather than "whatever the
replica ratio gives"? Write both answers in `MY-NOTES.md`.

Keep notes in `MY-NOTES.md` as you go. That file is reviewed for *reasoning*;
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
