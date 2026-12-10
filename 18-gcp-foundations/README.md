# 18 GCP foundations in depth

The organization under a GKE platform: resource hierarchy and IAM, organization policies,
networking (Shared VPC, firewall policies, Private Google Access, Cloud NAT, VPC Service
Controls), landing zones and the project factory as code, build and delivery (Artifact
Registry, Cloud Build, Cloud Deploy), and operating the org from its audit logs and asset
inventory. *(Chowdhary & Kulkarni; Costa & Hodun; Madamanchi; Ipsale & Gilioli)*

The lessons are written for an engineer joining a platform team whose estate is almost all
GCP and GKE: the questions are the ones that team answers every week (why is this denied, who
changed it, where does this project go, why can't the build reach the cluster). Every
challenge runs offline, with no GCP account: small evaluators model IAM, org policy, firewall
and VPC-SC decisions, Terraform plans a project factory with no provider, a checker reads
build and delivery configs, and a day of synthetic audit logs stands in for the real thing.
Each lesson ends with an optional, ungraded "on a real project" section for anyone with a
sandbox org. AWS equivalents appear in each lesson as the mapping, not the lead.

The module builds on, and doesn't repeat,
[f09](../00-fundamentals/f09-cloud-identity/) (cloud identity basics),
[08](../08-terraform/) (Terraform language, state, plan policy, pipelines, testing),
[09](../09-managed-kubernetes-cloud/) (GKE, Workload Identity, cloud load balancing,
landing-zone concepts) and [10](../10-cicd-gitops/) (pipeline design, GitOps). Secret Manager,
CAS and KMS are in [19](../19-pki-tls-secrets/), billing and cost in
[21](../21-cost-finops/), supply-chain signing in [11 l03](../11-devsecops/l03-supply-chain/).

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Resource hierarchy and IAM: inheritance, roles, service accounts and impersonation, conditions, deny policies](l01-hierarchy-and-iam/) | build to spec: fix an org's allow and deny policies until fifty least-privilege checks pass in an offline IAM evaluator, including guardrail checks the spec doesn't show | Python 3 |
| l02 | [Organization policies and guardrails: list and boolean constraints, inheritance, custom constraints, dry run](l02-org-policies/) | build to spec: write the org's policy set and a custom constraint so visible and held-out requests are allowed or refused correctly | Python 3 |
| l03 | [Networking: global VPCs, firewall rules and policies, Shared VPC, Private Google Access, Cloud NAT, private GKE, VPC Service Controls](l03-networking/) | analysis: decide sixteen flows through hierarchical and VPC firewall rules, plan non-overlapping GKE ranges, and decide twelve API calls against two perimeters | Python 3 |
| l04 | [Landing zones as code: stages, state and identities, the project factory, Config Connector vs Terraform](l04-landing-zones-as-code/) | break/fix + build to contract: rewrite a project factory so a plan over held-out requests models exactly the right resources and bad requests are refused | Python 3, Terraform 1.9+ (pinned 1.17.2 downloaded if missing) |
| l05 | [Build and delivery: Artifact Registry, Cloud Build, Cloud Deploy, Binary Authorization](l05-build-and-delivery/) | break/fix: make a service's `cloudbuild.yaml`, delivery pipeline, Skaffold config and cleanup policy pass a structure and platform-rule checker | Python 3, PyYAML |
| l06 | [Operating an org: audit logs, sinks, Security Command Center, Asset Inventory, quotas](l06-operating-an-org/) | investigation: answer an on-call ticket's four questions from a day of synthetic audit logs, misleading entries included | Python 3 (or `jq`) |

Order: l01, then l02, then l03; l04 uses all three; l05 and l06 can follow in either order
(l06's challenge refers back to l01-l04).

## Prerequisites

- [09 Managed Kubernetes in the cloud](../09-managed-kubernetes-cloud/), at least l01-l03.
- [08 Terraform](../08-terraform/) l01-l05 before l04.
- Comfort reading JSON and YAML, and writing short Python or `jq` queries.
