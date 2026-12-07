# 04 Containers

Image building, multi-stage and minimal images, registries, scanning, runtime security,
Compose for local stacks. *(Schenker)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [a1](drills/a1-compose-service-dns/) `a1-compose-service-dns` | Compose: connection refused between services | ~20m | Docker + Compose |
| [a2](drills/a2-compose-bind-address/) `a2-compose-bind-address` | Compose: published port refuses connections *(planned: spec only)* | ~25m | see Setup |
| [a3](drills/a3-compose-env-precedence/) `a3-compose-env-precedence` | Compose: wrong password despite the env file *(planned: spec only)* | ~25m | see Setup |
| [a4](drills/a4-compose-startup-order/) `a4-compose-startup-order` | Compose: api crashes on first start, fine on retry *(planned: spec only)* | ~25m | see Setup |
| [a5](drills/a5-compose-volume-shadowing/) `a5-compose-volume-shadowing` | Compose: MODULE_NOT_FOUND after adding a bind mount *(planned: spec only)* | ~20m | see Setup |
| [a6](drills/a6-compose-exits-zero/) `a6-compose-exits-zero` | Compose: worker exits immediately with code 0 *(planned: spec only)* | ~20m | see Setup |
