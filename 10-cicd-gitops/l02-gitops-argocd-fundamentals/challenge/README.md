# l02 challenge: the storefront team's four unhappy apps

**Type:** break/fix on the `course-argo` cluster. **Time:** 45-75 minutes. **Needs:** Docker,
k3d, kubectl, git, Python 3, and about 3 GiB of free memory (see
[the module README](../../README.md#the-course-argo-cluster-l02-l04)).

## The ticket

> **PLAT-6188** · storefront apps in Argo CD never settle
>
> The storefront team moved four services to Argo CD last week, each its own Application in
> their own project `m10-l02`. None of them is right:
>
> - **web** flips between OutOfSync and Synced all day, and its replica count won't sit still.
> - **api** has been OutOfSync since the first sync, but every sync "succeeds".
> - **worker** has never deployed anything.
> - **reports** isn't even comparing: its status is Unknown.
>
> The team asked for their project to be opened up ("just give us `*`"). The platform team
> said no: fix the apps, and change the project only where the apps genuinely need something
> it doesn't allow. Keep auto-sync with prune and self-heal on all four. web must keep
> autoscaling (3-4 replicas).

## Setup

```bash
./setup.sh
```

It creates the `course-argo` cluster if needed, a git repository `m10-l02` with the team's
config, your clone of it in `work/`, the namespaces the platform team made for the team, and
the AppProject and Applications (from `work/argocd/`).

- Workload manifests are under `work/apps/<service>/`. Change them in git: commit, then
  `git push`. Argo CD picks up a push within about 20 seconds.
- The AppProject and Applications are applied with kubectl by the platform team, not by Argo
  CD. After changing them in `work/argocd/`, commit and push **and** apply them:
  `kubectl --context k3d-course-argo apply -f argocd/project.yaml -f argocd/applications.yaml`.
- Start with what Argo CD says: `kubectl --context k3d-course-argo -n argocd get applications`,
  then each Application's `status.conditions`, `status.operationState` and
  `status.resources` (`-o yaml`). The UI is optional (see the module README).

## Done when

`./verify.sh` prints PASS. It checks, from the outside:

- the AppProject still limits the team to its repository, this cluster, `m10-l02-*`
  namespaces, no cluster-scoped kinds beyond what the apps need, and the platform team's
  blacklist;
- all four Applications are still automated with prune and self-heal, in project `m10-l02`,
  and Synced and Healthy at the commit `main` points to;
- they stay that way for 60 seconds with no new sync starting (nothing fighting Argo CD);
- web still has its HPA and runs at least its minimum.

It takes up to about four minutes.

## Rules

- **No AI assistance.** Argo CD docs, `kubectl explain`, `kubectl get -o yaml` and the
  Application's own status are enough.
- Fix things in git (and the Application/AppProject files), not with `kubectl edit` on the
  workloads.
- Don't read `verify.sh` first, and don't edit `starter/`, `verify.sh` or `../../lib-argo/`.
- Fill in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh                  # this lesson's resources, then the whole course-argo cluster
./teardown.sh --keep-cluster   # keep the cluster for l03 / l04
```
