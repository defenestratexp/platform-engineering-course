# 08 Terraform

Language, state and backends, modules and module design, refactoring (`moved`, `import`),
testing, secrets and sensitive values, pipelines. *(Hafner)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [c1](drills/c1-terraform-blast-radius/) `c1-terraform-blast-radius` | Terraform: plan wants to destroy and recreate everything | ~30m | terraform, Python 3 |
| [c2](drills/c2-terraform-perpetual-diff/) `c2-terraform-perpetual-diff` | Terraform: the plan is never clean | ~35m | terraform |
| [c3](drills/c3-terraform-refactor-destroys/) `c3-terraform-refactor-destroys` | Terraform: the tidy-up that wants to delete production | ~30m | terraform, Python 3 |
| [c4](drills/c4-terraform-dependency-order/) `c4-terraform-dependency-order` | Terraform: works for everyone who has already run it | ~25m | terraform |
| [c5](drills/c5-terraform-already-exists/) `c5-terraform-already-exists` | Terraform: apply fails, the resource already exists | ~25m | Docker, terraform |
| [c6](drills/c6-terraform-state-locked/) `c6-terraform-state-locked` | Terraform: every pipeline run fails to get the state lock | ~20m | Docker, terraform, curl |
| [c7](drills/c7-terraform-invalid-for-each/) `c7-terraform-invalid-for-each` | Terraform: adding one item to a list breaks the plan | ~30m | terraform |
| [c8](drills/c8-terraform-secret-in-logs/) `c8-terraform-secret-in-logs` | Terraform: the database password is in the build log | ~25m | terraform |
| [c9](drills/c9-terraform-write-module/) `c9-terraform-write-module` | Terraform: write the module everyone keeps copy-pasting | ~25m | terraform, Python 3 |
| [c10](drills/c10-terraform-count-to-foreach/) `c10-terraform-count-to-foreach` | Terraform: onboard ledger-staging without rotating everyone's password | ~25m | terraform, Python 3 |
