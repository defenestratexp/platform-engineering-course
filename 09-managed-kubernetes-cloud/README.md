# 09 Managed Kubernetes and cloud

EKS and GKE side by side: cluster networking, node groups and pools, IRSA and Workload
Identity, load balancers, multi-region design. ☁ labs, Terraform-built.
*(Orr; Shrivastava et al.)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [h1](drills/h1-iam-policy-evaluation/) `h1-iam-policy-evaluation` | IAM: the deploy role that can read the customer data bucket *(planned: spec only)* | ~45m | ☁ AWS account (talk-through until built) |
| [h2](drills/h2-vpc-no-egress/) `h2-vpc-no-egress` | VPC: the private subnet that cannot reach anything *(planned: spec only)* | ~45m | ☁ AWS account (talk-through until built) |
| [h3](drills/h3-s3-cross-account-denied/) `h3-s3-cross-account-denied` | S3: cross-account read denied, and the bucket policy allows it *(planned: spec only)* | ~40m | ☁ AWS account (talk-through until built) |
