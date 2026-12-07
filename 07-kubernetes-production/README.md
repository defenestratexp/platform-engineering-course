# 07 Running Kubernetes in production

Multi-tenancy, RBAC, admission control, Pod Security, secrets, autoscaling, upgrades,
Helm. *(Rosso, Lander & Brand; Domingus & Arundel)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [b5](drills/b5-k8s-forbidden/) `b5-k8s-forbidden` | Kubernetes: the bot gets 403 after a namespace move | ~25m | k3d `practice` cluster, kubectl |
| [b6](drills/b6-k8s-hardening-timeouts/) `b6-k8s-hardening-timeouts` | Kubernetes: everything times out after the hardening PR | ~30m | k3d `practice` cluster, kubectl |
| [b10](drills/b10-k8s-restricted-namespace/) `b10-k8s-restricted-namespace` | Kubernetes: the status page vanished after the namespace baseline | ~30m | k3d `practice` cluster, kubectl, jq |
| [b11](drills/b11-k8s-sa-token-overreach/) `b11-k8s-sa-token-overreach` | Kubernetes: the pentest got every Secret from the storefront | ~35m | k3d `practice` cluster, kubectl, jq |
