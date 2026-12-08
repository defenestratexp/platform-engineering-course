# 07 Running Kubernetes in production

Multi-tenancy, RBAC, admission control, Pod Security, secrets, autoscaling, upgrades,
Helm. *(Rosso, Lander & Brand; Domingus & Arundel)*

The lessons take the core objects from [05](../05-kubernetes-core/) and
[06](../06-kubernetes-networking/) onto a shared, audited platform: many tenants on one
cluster, rules enforced at admission, credentials handled properly, capacity shared fairly,
and the day-2 work of audit, backup and restore. Every challenge runs on the k3d `practice`
cluster in its own `m07-*` namespaces; anything cluster-scoped a challenge creates
(ClusterRoles, admission policies, PriorityClasses) is named `m07-lNN-*`, labelled
`course=platform-engineering`, and removed by its `teardown.sh`.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Multi-tenancy and RBAC: tenants, roles, aggregation, escalate/bind/impersonate, quotas](l01-multi-tenancy-and-rbac/) | break/fix: an access review of two tenants, graded by an allow-and-deny `can-i` matrix | k3d `practice`, kubectl, jq |
| l02 | [Admission control and policy: ValidatingAdmissionPolicy, webhooks, Pod Security, Gatekeeper and Kyverno](l02-admission-and-policy/) | build: five Deny rules and one Warn rule in CEL, with parameters and an exempt namespace | k3d `practice` (Kubernetes 1.30+), kubectl, jq |
| l03 | [Secrets management: what Secrets protect, encryption at rest, external stores, rotation](l03-secrets-management/) | break/fix: sweep a namespace and its repo for leaked credentials, rotate both | k3d `practice`, kubectl, jq |
| l04 | [Autoscaling and capacity: HPA behaviour, VPA, node autoscaling, priority ladders, PDBs](l04-autoscaling-and-capacity/) | break/fix: an HPA that can't compute then thrashes, a tier-1 service that blocks drains, an uncapped batch fleet | k3d `practice` with metrics-server, kubectl, jq |
| l05 | [Day-2 operations: audit, backup, restore and upgrades](l05-day2-operations/) | build: backup and restore scripts, graded by a restore drill into a fresh namespace | k3d `practice`, kubectl, jq |

Order: l01 first; l02 and l03 build on its RBAC. l04 and l05 can be done in any order
after l01. Cluster upgrades are covered in
[09/l01](../09-managed-kubernetes-cloud/l01-gke-and-eks-architecture/), and Helm in
[05/l08](../05-kubernetes-core/l08-config-packaging/). Related drills: after l01, [b5](drills/b5-k8s-forbidden/)
and [b11](drills/b11-k8s-sa-token-overreach/); after l02, [b10](drills/b10-k8s-restricted-namespace/);
after [06/l06](../06-kubernetes-networking/l06-network-policy/), [b6](drills/b6-k8s-hardening-timeouts/).

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [b5](drills/b5-k8s-forbidden/) `b5-k8s-forbidden` | Kubernetes: the bot gets 403 after a namespace move | ~25m | k3d `practice` cluster, kubectl |
| [b6](drills/b6-k8s-hardening-timeouts/) `b6-k8s-hardening-timeouts` | Kubernetes: everything times out after the hardening PR | ~30m | k3d `practice` cluster, kubectl |
| [b10](drills/b10-k8s-restricted-namespace/) `b10-k8s-restricted-namespace` | Kubernetes: the status page vanished after the namespace baseline | ~30m | k3d `practice` cluster, kubectl, jq |
| [b11](drills/b11-k8s-sa-token-overreach/) `b11-k8s-sa-token-overreach` | Kubernetes: the pentest got every Secret from the storefront | ~35m | k3d `practice` cluster, kubectl, jq |
