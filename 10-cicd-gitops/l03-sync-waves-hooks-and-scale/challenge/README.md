# l03 challenge: the bootstrap that only works by hand

**Type:** break/fix on the `course-argo` cluster. **Time:** 60-90 minutes. **Needs:** Docker,
k3d, kubectl, git, Python 3, and about 3 GiB of free memory (see
[the module README](../../README.md#the-course-argo-cluster-l02-l04)).

## The ticket

> **PLAT-6231** · DR drill: cluster bootstrap failed
>
> In yesterday's disaster-recovery drill we applied `bootstrap/root.yaml` to a fresh cluster,
> as the runbook says. Nothing came up by itself. Someone got it going by syncing things by
> hand in an order they remembered, so we know it *can* work. Findings:
>
> 1. The root never got past its first step, and the services ApplicationSet showed an error.
> 2. The feature-flag resources (`platform/flags`) failed because their CRD
>    (`platform/crds`) didn't exist yet.
> 3. checkout's sync hung forever "waiting for healthy state" of its Deployment.
> 4. On the attempt where checkout did come up, its pods started while the schema migration
>    (`db-migrate`) was still running. In production that's an outage: the new release must
>    never run against the old schema.
>
> Requirements for the fix:
>
> - Applying `bootstrap/root.yaml` alone, on a cluster with only Argo CD, brings everything
>   up with nobody touching anything.
> - The services ApplicationSet makes exactly one Application per service directory under
>   `services/` (a directory whose name starts with `_` is not a service), named
>   `m10-l03-svc-<directory>`, deploying `services/<directory>` to namespace
>   `m10-l03-<directory>` on this cluster.
> - checkout's migration finishes before any checkout pod of the release starts, on every
>   release, and checkout's config exists before its pods start.

## Setup

```bash
./setup.sh
```

It creates the `course-argo` cluster if needed, the git repository `m10-l03`, your clone in
`work/`, and applies `work/bootstrap/root.yaml` (the root Application, `m10-l03-root`).
Everything else comes from git: edit in `work/`, commit, `git push`. Argo CD picks up a push
within about 20 seconds; a sync that is already retrying keeps going with the commit it
started with for a few minutes (the l02 tutorial says what to do about that).

Useful views: `kubectl --context k3d-course-argo -n argocd get applications,applicationsets`,
each Application's `status.operationState` (`-o yaml`), the ApplicationSet's
`status.conditions`, and events and pods in the `m10-l03-*` namespaces.

## Done when

`./verify.sh` prints PASS. It runs in two stages:

1. Every `m10-l03-*` Application is Synced and Healthy at the commit `main` points to, and the
   ApplicationSet generated exactly the Applications above. If not, it stops here.
2. **A bootstrap from scratch**: it deletes `m10-l03-root` and everything it created
   (including the `m10-l03-*` namespaces and the CRD), applies `bootstrap/root.yaml` from
   `main`, and waits for everything to converge. Then it checks the order things happened in
   (CRD before flags; migration completed, and config present, before checkout's pods).

Stage 2 takes a few minutes and leaves you with the same state, freshly built.

## Rules

- **No AI assistance.** Argo CD docs and the objects' own status and events are enough.
- Fix it in git. Don't change Argo CD's configuration (`argocd-cm` and friends) or anything
  outside the `m10-l03` objects, and don't sync or create things by hand to get past a step:
  stage 2 will undo it.
- Don't read `verify.sh` first, and don't edit `starter/`, `verify.sh`, `_l03_lib.sh` or
  `../../lib-argo/`.
- Fill in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh                  # this lesson's resources, then the whole course-argo cluster
./teardown.sh --keep-cluster   # keep the cluster for l04
```
