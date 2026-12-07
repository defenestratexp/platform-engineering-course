# 15 Platform engineering

Internal developer platforms, golden paths, platform as a product, anti-patterns.
*(Oliver et al.; Korbacher et al.; Bachlmayr et al.)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

Build exercises: tooling other teams depend on. See the [drills index](drills/README.md) for order, where your code goes, and prerequisites.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [p1](drills/p1-api-breaking-changes/) `p1-api-breaking-changes` | Platform SDK: is this API change breaking? | ~60m | Python 3 |
| [p2](drills/p2-go-sdk-client/) `p2-go-sdk-client` | Platform SDK: a Go client library for the deploy API | ~3h | Go 1.26+ |
| [p3](drills/p3-sdk-release/) `p3-sdk-release` | Platform SDK: release it like other teams depend on it | ~2h | Go 1.26+, git |
| [p4](drills/p4-toolenv-cli/) `p4-toolenv-cli` | Platform SDK: one launcher, every team's pinned tools | ~3h | Docker, Python 3 |
| [p5](drills/p5-jenkins-lib-release/) `p5-jenkins-lib-release` | Platform SDK: version the Jenkins shared library and deprecate a flag | ~2.5h | Docker, git, make |
| [p6](drills/p6-tf-module-policy/) `p6-tf-module-policy` | Platform SDK: a policy gate for the Terraform module library | ~1.5h | Python 3 |
| [p7](drills/p7-golden-path-template/) `p7-golden-path-template` | Platform SDK: a golden-path template for new services | ~2h | Go 1.26+, Python 3, make, curl |
| [p8](drills/p8-adoption-report/) `p8-adoption-report` | Platform SDK: who actually uses the platform? | ~50m | Python 3 |
