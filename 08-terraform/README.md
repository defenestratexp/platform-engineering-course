# 08 Terraform

Language, state and backends, modules and module design, refactoring (`moved`, `import`),
testing, secrets and sensitive values, pipelines. *(Hafner)*

The lessons build on [f08 Terraform mental model](../00-fundamentals/f08-terraform-mental-model/)
(configuration, state, plan, `count` versus `for_each`, `moved`, secrets). The l01-l04
challenges run locally with the `random` and `local` providers and `terraform_data`, so
they need no cloud credentials; the tutorials show the `google` and `aws` equivalents.
l09 covers Ansible, the configuration-management complement to Terraform's provisioning,
applied to Kubernetes with the `kubernetes.core` collection. *(Berton; Cade)* The drills
below are extra practice, linked from the lessons they fit.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [The HCL language: types, expressions, iteration](l01-hcl-language/) | build: one typed `platform` input → instance map, subnet plan, rendered inventory, and validation that rejects bad input | terraform, jq |
| l02 | [Module design that scales](l02-module-design/) | build: refactor three copy-pasted stacks into one module called with `for_each`, against live state, with zero changes | terraform, jq |
| l03 | [Reading and controlling the plan](l03-the-plan/) | build: a plan gate that reads `terraform show -json` and blocks protected deletes, forbidden replacements and oversized plans | terraform, jq (Go optional) |
| l04 | [State: backends, locking, imports and surgery](l04-state/) | build: split a monolithic state into network and app stacks and adopt an unmanaged resource, recreating nothing | terraform, jq |
| l05 | [Code quality gates in CI](l05-quality-gates/) | see the lesson | terraform |
| l06 | [Delivery pipelines and drift](l06-delivery-pipelines/) | see the lesson | terraform |
| l07 | [Testing and refactoring with terraform test](l07-testing-refactoring/) | see the lesson | terraform |
| l08 | [Providers, multi-region and advanced patterns](l08-advanced-providers/) | see the lesson | terraform |
| l09 | [Ansible for Kubernetes](l09-ansible-for-kubernetes/) | fix: a deploy role for dev and prod on k3d that reports changes every run, gets replicas wrong by variable precedence, renders invalid YAML for prod, races its own smoke test and keeps tokens in plain text; graded by running it twice per environment | k3d `practice`, kubectl, Python 3.12+ (ansible-core + kubernetes.core installed into the challenge's `.cache/` if missing; ansible-lint optional) |

Order: l01-l04 in order; l02 assumes l01's types and `for_each`, and l04 assumes l02's
`moved` blocks. l05-l08 build on all four. l09 needs only l06 (pipelines) and
[05 l08](../05-kubernetes-core/l08-config-packaging/) (Helm).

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
