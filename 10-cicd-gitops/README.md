# 10 CI/CD and GitOps

Pipelines, Argo CD, progressive delivery, promotion between environments.
*(Domingus & Arundel; Berton)* The Argo CD lessons also draw on Block and Hernandez,
*Argo CD: Up and Running*.

The lessons build on [05 l08](../05-kubernetes-core/l08-config-packaging/) (Helm and
Kustomize), [08 l06](../08-terraform/l06-delivery-pipelines/) (pipelines, OIDC, promotion for
infrastructure) and [09 l04](../09-managed-kubernetes-cloud/l04-multi-region-and-fleet/)
(ApplicationSets across a fleet, RollingSync), and don't repeat them.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Pipeline design: stages, gates, artifacts and supply chain](l01-pipeline-design/) | review and fix a GitHub Actions release pipeline and composite action: fork PRs with secrets, broad tokens, unpinned actions, rebuild-per-environment, no concurrency, long-lived keys, a path-filtered required check; graded offline | Python 3 + PyYAML (actionlint optional) |
| l02 | [GitOps and Argo CD fundamentals](l02-gitops-argocd-fundamentals/) | four Applications stuck OutOfSync, Missing or refused (an HPA fight, a server-filled field, a missing namespace, an AppProject); fix them in git without loosening the project more than needed | `course-argo` cluster |
| l03 | [Sync waves, hooks and Argo CD at scale](l03-sync-waves-hooks-and-scale/) | an app-of-apps that can't bootstrap (CRD after its resources, a config map after its consumer, a migration racing the release) and an ApplicationSet that needs one Application per service directory; graded by a bootstrap from scratch | `course-argo` cluster |
| l04 | [Progressive delivery with Argo Rollouts](l04-progressive-delivery/) | turn a Deployment into a canary Rollout with web-metric analysis; the grader releases a bad version (must abort on its own) and a good one (must promote) | `course-argo` cluster |

Order: l01 → l02 → l03 → l04.

### The `course-argo` cluster (l02-l04)

Argo CD is cluster-wide, so these lessons don't use `practice`. They share a dedicated k3d
cluster, `course-argo` (one server node, k3s v1.35.5, Argo CD v3.6.4, and Argo Rollouts
v1.10.2 from l04), with a small read-only git server inside it. You edit a normal git clone in
`challenge/work/` and `git push`; the push lands in a bare repository under
`~/.local/state/course-argo/git`, and Argo CD reads it at
`git://git.course-git.svc.cluster.local/<lesson>.git`.

- Each lesson's `setup.sh` creates the cluster if it doesn't exist (2-4 minutes the first time;
  it needs about 3 GiB of free memory) and reuses it if it does.
- Each lesson's `teardown.sh` removes that lesson's resources and then **deletes the whole
  cluster**. Pass `--keep-cluster` to keep it for the next lesson.
- [`lib-argo/course-argo.sh`](lib-argo/course-argo.sh) `up | status | down` manages it by hand.
- Your current kubectl context is never changed. Use `kubectl --context k3d-course-argo ...`,
  or switch with `kubectl config use-context k3d-course-argo` (and back afterwards).
- Argo CD here re-reads git every 20 seconds. To make it look now:
  `kubectl --context k3d-course-argo -n argocd annotate application <name> argocd.argoproj.io/refresh=normal --overwrite`.
- The `argocd` CLI and UI are optional. UI: `kubectl --context k3d-course-argo -n argocd
  port-forward svc/argocd-server 8443:443`, user `admin`, password from the
  `argocd-initial-admin-secret` Secret.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [g1](drills/g1-pipeline-exit-masked/) `g1-pipeline-exit-masked` | CI: the pipeline is green and the tests are failing | ~30m | see Setup |
| [g2](drills/g2-gha-workflow-defects/) `g2-gha-workflow-defects` | GitHub Actions: review this workflow before it ships | ~40m | Python 3 |
| [g3](drills/g3-deploy-not-idempotent/) `g3-deploy-not-idempotent` | Deploys: cannot run it twice, cannot get back *(planned: spec only)* | ~35m | see Setup |
