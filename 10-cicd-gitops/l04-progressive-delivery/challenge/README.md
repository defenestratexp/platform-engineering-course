# l04 challenge: checkout gets a canary

**Type:** build to a contract on the `course-argo` cluster. **Time:** 60-90 minutes.
**Needs:** Docker, k3d, kubectl, git, Python 3 with PyYAML, and about 3 GiB of free memory
(see [the module README](../../README.md#the-course-argo-cluster-l02-l04)). The
`kubectl argo rollouts` plugin is optional.

## The ticket

> **PLAT-6302** · checkout: progressive delivery
>
> Last month checkout 2.7 rolled out to every pod in four minutes and took 31% of payments
> down with it; it passed its readiness probe the whole time. From now on checkout releases
> go out as a canary that checks itself.
>
> - Replace the checkout Deployment with an **Argo Rollouts canary**: part of the pods first,
>   then more, then all, with an automatic check before it goes past the first step.
> - The check: every checkout build reports its own health at `GET /status.json` on port
>   8080, for example `{"version":"1.0.0","errorRate":0.002}`. Use the Rollouts **web**
>   metric provider against the **canary pods only**, and treat an error rate above 5% as a
>   failure. A failed check must abort the release with no one watching.
> - A healthy release must go all the way to 100% within 5 minutes; a bad one must be
>   aborted within 4 minutes of being released.
> - Releases keep working the way CI does them today: CI changes `newTag` for image `checkout`
>   in `apps/checkout/kustomization.yaml` on `main` and pushes. Nothing else.

The builds available in the cluster are `1.0.0`, `1.1.0`, `1.2.0` and `1.3.0`
(`course.local/m10-l04/checkout`). Release management says 1.1.0 is the one that's bad; don't
take their word for it, and don't special-case a version.

## Setup

```bash
./setup.sh
```

It creates the `course-argo` cluster if needed, installs Argo Rollouts, builds the four
checkout images and loads them into the cluster, creates the git repository `m10-l04` and your
clone in `work/`, and applies the Argo CD Application `m10-l04-checkout` (namespace `m10-l04`).
checkout 1.0.0 is running as a Deployment.

Edit in `work/`, commit, `git push`; Argo CD syncs within about 20 seconds. The Application
itself is in `work/argocd/application.yaml` (re-apply it with kubectl if you change it).

## Done when

`./verify.sh` prints PASS. It plays CI:

1. It waits for `m10-l04-checkout` to be Synced and Healthy at `main`, and checks that checkout
   now runs as a canary Rollout (with a partial step and analysis) and that no Deployment is
   still running checkout pods next to it.
2. It releases **1.1.0** (changes `newTag`, commits, pushes) and waits up to 4 minutes for the
   rollout to abort because an AnalysisRun failed, then checks that only the previous version
   is left running.
3. It releases a good version and waits up to 5 minutes for it to be fully promoted, with
   analysis that ran and passed.

Verify pushes these commits to `main` itself: run `git pull` in `work/` afterwards. If a
previous run left `main` on 1.1.0, it first rolls `main` back to the version actually running
(a `git revert` in spirit). A run takes one to three minutes.

## Rules

- **No AI assistance.** The Argo Rollouts docs, `kubectl explain rollout.spec` (the CRDs are
  installed) and the objects' status are enough.
- Everything goes through git; don't `kubectl apply` workloads in `m10-l04` yourself.
- Keep `apps/checkout/kustomization.yaml` with one `images` entry named `checkout`, as CI
  needs it.
- Don't read `verify.sh` first, and don't edit `starter/`, `images/`, `verify.sh`,
  `_l04_lib.sh` or `../../lib-argo/`.
- Fill in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh                  # this lesson's resources and images, then the whole course-argo cluster
./teardown.sh --keep-cluster   # keep the cluster
```
