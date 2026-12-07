# 09 Managed Kubernetes and cloud

EKS and GKE side by side: cluster networking, node groups and pools, IRSA and Workload
Identity, load balancers, multi-region design. ☁ labs, Terraform-built.
*(Orr; Shrivastava et al.)*

The lessons lead with GKE and map every concept to EKS. They build on
[f09 Cloud identity](../00-fundamentals/f09-cloud-identity/),
[06 l07 Cloud networking](../06-kubernetes-networking/l07-cloud-networking/) and
[08 Terraform](../08-terraform/) (l02 module design, l08 providers and multi-region), and
don't repeat them. Every graded challenge runs **without cloud credentials**: offline against
realistic `gcloud`/`aws`/`kubectl` output, or on the local k3d cluster `practice` in its own
`m09-lNN` namespace. l02 adds optional ☁ labs that build the same failure on a real GKE or EKS
cluster with Terraform.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [GKE and EKS architecture: control plane, node options, versions and upgrades](l01-gke-and-eks-architecture/) | plan a 1.35 upgrade (order, skew, per-pool surge/blue-green against quota, window, freeze exclusion), graded by simulation; then make a storefront survive a surge-style drain on k3d with zero failed requests | Python 3, kubectl, k3d (2 nodes) |
| l02 | [Workload identity on GKE and EKS](l02-workload-identity/) | identity chain debugger: 19 broken workloads (12 GKE, 7 EKS) as real-shaped CLI output; name the first broken link and the fix command. Optional ☁ GKE and EKS labs (Terraform, ☁ untested: validate only) | Python 3 (☁: Terraform, gcloud or aws) |
| l03 | [GKE networking and load balancers in practice](l03-gke-networking-and-lbs/) | fix a storefront on the shared Gateway: GatewayClass, route attachment, routing, HealthCheckPolicies, firewall and NetworkPolicy for Google's probers; modelled offline, dry-run on k3d | Python 3 + PyYAML (kubectl optional) |
| l04 | [Multi-region clusters, fleets and cost](l04-multi-region-and-fleet/) | fix a fleet ApplicationSet (selector, names, destinations, Go templates, staging → canary → prod RollingSync) and write the failover, Spot and commitment plan | Python 3 + PyYAML |

Order: l01 → l02 → l03 → l04. l02 assumes f09; l03 assumes 06 l05 and l07; l04 uses all three.
The drills below are extra practice for IAM and VPC fundamentals.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [h1](drills/h1-iam-policy-evaluation/) `h1-iam-policy-evaluation` | IAM: the deploy role that can read the customer data bucket *(planned: spec only)* | ~45m | ☁ AWS account (talk-through until built) |
| [h2](drills/h2-vpc-no-egress/) `h2-vpc-no-egress` | VPC: the private subnet that cannot reach anything *(planned: spec only)* | ~45m | ☁ AWS account (talk-through until built) |
| [h3](drills/h3-s3-cross-account-denied/) `h3-s3-cross-account-denied` | S3: cross-account read denied, and the bucket policy allows it *(planned: spec only)* | ~40m | ☁ AWS account (talk-through until built) |
