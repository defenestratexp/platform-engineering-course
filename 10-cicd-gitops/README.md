# 10 CI/CD and GitOps

Pipelines, Argo CD, progressive delivery, promotion between environments.
*(Domingus & Arundel; Berton)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [g1](drills/g1-pipeline-exit-masked/) `g1-pipeline-exit-masked` | CI: the pipeline is green and the tests are failing | ~30m | see Setup |
| [g2](drills/g2-gha-workflow-defects/) `g2-gha-workflow-defects` | GitHub Actions: review this workflow before it ships | ~40m | Python 3 |
| [g3](drills/g3-deploy-not-idempotent/) `g3-deploy-not-idempotent` | Deploys: cannot run it twice, cannot get back *(planned: spec only)* | ~35m | see Setup |
