# l04 Landing zones as code

By the end you can lay out a GCP landing zone as Terraform stages with their own state and
service accounts, write a project factory that turns a reviewed request into a compliant
project, keep each stage to what it owns, and say when Config Connector is the better tool.

## Why it matters on a platform team

The landing zone is the platform's first product: every team's projects, networks and
guardrails come out of it. Built by hand it drifts in a month; built as one giant Terraform
root it becomes the change nobody dares to apply. What works is a small number of stages, each
with a clear owner, a narrow identity and its own state, plus a **project factory** so that "I
need a project" is a pull request, not a ticket. [09 l06](../../09-managed-kubernetes-cloud/l06-cloud-architecture-tradeoffs/)
explains what a landing zone contains; this lesson is how to build and run it.

## Concepts

### Stages: split by owner, lifetime and blast radius

Google's reference implementation (the enterprise foundations blueprint, published as
Terraform) and the community's Fabric FAST both split the foundation into stages that build on
each other. The names differ; the shape is the same:

| Stage | Creates | Changes | Typical approver |
|---|---|---|---|
| **0 bootstrap** | seed project, state buckets, one service account per later stage, CI wiring | almost never | org admins |
| **1 org** | folders, org policies (l02), org-level IAM and deny policies (l01), central log sinks (l06) | monthly | security + platform |
| **2 environments** | per-environment folders and shared projects (secrets, monitoring) | rarely | platform |
| **3 networks** | Shared VPC host projects, subnets, firewall policies, NAT, DNS, hybrid links (l03) | weekly | network team |
| **4 projects** | service projects from requests: the project factory | daily | platform, light review |
| **5 app infra** | what runs in a project: clusters, databases, buckets | many times a day | the owning team |

Why split at all:

- **Blast radius.** A typo in a team's bucket can't plan a change to an org policy if the two
  live in different roots.
- **Least privilege for automation.** Each stage's pipeline impersonates its *own* service
  account (l01). The projects stage's SA can create projects in three folders and bind a few
  roles; it can't touch org policies. The org stage's SA can, and runs rarely, with approval.
- **Speed.** Planning the project factory shouldn't refresh every firewall rule in the org.
- **Ownership.** Each stage has a CODEOWNERS entry and an approver who understands it.

A stage reads what it needs from earlier ones and **owns nothing it didn't create**. The
projects stage needs folder IDs, the billing account and the Shared VPC host; it reads them as
outputs of stages 1 and 3 (a `terraform_remote_state` data source, a data source looking the
resource up, or outputs the pipeline exports to a file). It never declares a `google_folder`.
Two roots managing one resource fight on every apply.

### A layout that works

```text
foundation/
  0-bootstrap/          main.tf  backend.tf  (state: gs://exm-tfstate-seed/bootstrap)
  1-org/                folders.tf  org-policies.tf  iam.tf  log-sinks.tf
  3-networks/           shared-vpc-prod.tf  shared-vpc-nonprod.tf  firewall-policies.tf
  4-projects/
    main.tf             reads requests/, calls the factory once per request
    requests/           payments-ledger-prod.yaml  search-sandbox.yaml ...
    modules/project-factory/
modules/                shared modules, versioned (tags), used by stages and app teams
```

Each stage's backend:

```hcl
terraform {
  backend "gcs" {
    bucket = "exm-tfstate-foundation"
    prefix = "4-projects"
  }
}

provider "google" {
  impersonate_service_account = "sa-tf-projects@exm-seed-bootstrap.iam.gserviceaccount.com"
}
```

- The **GCS backend** stores state as an object and locks with a lock object; turn on object
  versioning so a bad state write can be rolled back, and uniform bucket-level access so IAM is
  the only way in. State holds every attribute of every resource, secrets included: who can
  read the bucket can read them.
- **Impersonation in the provider** keeps the pipeline's own identity tiny: it only needs
  `roles/iam.serviceAccountTokenCreator` on each stage SA it runs. Humans running a plan
  locally impersonate the same SA, so local and CI plans see the same permissions.
- Some APIs (billing budgets, a few others) bill quota to a project you name. The provider's
  `user_project_override` and `billing_project` settings control this; check the provider docs
  if a call fails with a quota-project or "API not enabled on the caller's project" error.

**Bootstrap is the only chicken-and-egg.** Stage 0 creates the bucket its own state should
live in and the SAs everything else runs as. The usual sequence: an org admin applies it once
with their own credentials and local state, migrates the state into the bucket it created
(`terraform init -migrate-state`), and from then on only the pipeline applies, with that admin's
standing access removed.

### The project factory

A **project factory** is a module (and a pipeline) that turns a small request into a project
with everything the platform requires. The request is data, reviewed in a pull request:

```yaml
team: payments
app: ledger
env: prod
owners_group: payments-eng@example.com
cost_center: cc-4100
budget_usd: 2500
apis: [container.googleapis.com, secretmanager.googleapis.com]
network:
  subnet: prod-gke-usc1
```

and the factory decides everything else:

| Concern | What the factory does |
|---|---|
| Naming | a project ID from a convention (`exm-payments-ledger-prd`), checked against the 6-30 character rule before anything is created |
| Placement | the folder for the environment, so l01's IAM and l02's org policies apply on day one |
| Billing and cost | the billing account from stage 1, labels for allocation (team, app, env, cost center), a budget with alert thresholds |
| APIs | a baseline set plus the requested ones, with `disable_on_destroy = false` so removing a line doesn't break running workloads |
| Identity | a deployer service account per project; the CI identity gets Token Creator **on that SA**, not on the project |
| Access | groups get predefined roles chosen by environment (read-only in prod), always additive `_iam_member` resources |
| Network | attach to the Shared VPC host and grant Network User on the **subnet** the request names, refusing a subnet from another environment |
| Safety | `deletion_policy = "PREVENT"` on prod projects (the provider's guard against `terraform destroy`; check your provider version's default), and no default network |

Refusing bad input is part of the product. Use variable `validation` blocks for things the
input alone decides (`env` is one of three) and `lifecycle { precondition }` for things that
need computed values (the generated ID's length, whether the subnet's environment matches).
The error should say what to change:

```hcl
lifecycle {
  precondition {
    condition     = length(local.project_id) <= 30
    error_message = "Project ID ${local.project_id} is longer than 30 characters; shorten team or app."
  }
}
```

You don't have to write the factory from nothing: `terraform-google-modules/project-factory/google`
and Fabric's `project` module do most of this. Wrapping one in your own thin module, with your
conventions and validations, is the common pattern. Whatever you use, pin versions.

### Testing a stage without a cloud

A plan needs credentials for the real provider, so the cheap checks run without one:
`terraform fmt -check`, `terraform validate` (needs the provider binary after `init`, but no
credentials), policy checks on the plan JSON (08 l05), and `terraform test` with mocked
providers (08 l07). The challenge goes one step further: every GCP resource is modelled as a
`terraform_data` whose `input` holds the type and the arguments it would have, so the whole
factory plans offline and the plan JSON can be checked like a real one.

### Config Connector vs Terraform

**Config Connector** (KCC) is a Kubernetes operator that represents GCP resources as custom
resources and reconciles them continuously. **Config Controller** is the managed version (KCC
plus Config Sync and Policy Controller, run for you). An illustrative bucket:

```yaml
apiVersion: storage.cnrm.cloud.google.com/v1beta1
kind: StorageBucket
metadata:
  name: exm-payments-ledger-prd-exports
  namespace: payments-ledger-prod
  annotations:
    cnrm.cloud.google.com/project-id: exm-payments-ledger-prd
spec:
  location: US
  uniformBucketLevelAccess: true
```

| | Terraform | Config Connector |
|---|---|---|
| Model | plan, review, apply; state file | desired state in the Kubernetes API; controller reconciles forever |
| Drift | found at the next plan (or a drift job) | corrected automatically, which can also fight a human fixing an incident |
| Review | the plan is the diff | the manifest diff; no plan of side effects |
| Coverage | nearly every GCP API, plus other clouds and SaaS | most common GCP resources; check the supported list |
| Identity | the pipeline's SA per stage | a Google SA per namespace (or cluster), via Workload Identity |
| Fits | the foundation: org, folders, networks, the factory | app teams already doing GitOps who want their buckets and Pub/Sub topics next to their Deployments |

A common split: Terraform for stages 0-4, and either Terraform or KCC for stage 5, chosen per
team. Google also offers **Infrastructure Manager**, a managed service that runs Terraform for
you with state and logs in your project; check its current feature set if you'd rather not run
the pipeline yourself.

## Try it

```bash
cd challenge
./setup.sh                    # finds or downloads terraform, copies starter/ to work/, init
terraform -chdir=work plan    # or the path setup.sh printed
```

The plan succeeds: the starter factory "works". Now read what it would build:

```bash
terraform -chdir=work plan -out=/tmp/l04.tfplan
terraform -chdir=work show -json /tmp/l04.tfplan > /tmp/l04-plan.json
python3 -c '
import json, collections
p = json.load(open("/tmp/l04-plan.json"))
c = collections.Counter(r["change"]["after"]["input"]["type"] for r in p["resource_changes"])
for t, n in sorted(c.items()): print(f"{n:3} {t}")'
rm -f /tmp/l04.tfplan /tmp/l04-plan.json
```

Before opening the module, list from that count alone which resources a project stage should
never model, and which required ones are missing. Then compare the project IDs in the plan
with the 30-character limit and the naming convention in the challenge README.

## Common mistakes

- **One root for the whole foundation.** Every plan touches everything; every change needs
  the most privileged identity.
- **A stage declaring something an earlier stage owns** (folders in the project factory,
  subnets in an app stack). Two states, one resource, endless diffs.
- **Authoritative IAM resources** (`_iam_policy`, `_iam_binding`) in a factory: they remove
  grants made by other stacks and by Google for service agents.
- **Token Creator for CI on the project** instead of on the deployer SA (l01).
- **Network User on the host project** instead of the subnet (l03).
- **Hard-coded billing accounts and folder IDs.** The next reorganisation breaks every request.
- **No validation in the factory**, so the API rejects a 31-character project ID halfway
  through an apply, after other resources were created.
- **`disable_on_destroy = true`** (the old default) on services: removing a line from the
  request disables an API that running workloads use.
- **Bootstrap applied from a laptop forever.** Migrate its state and hand it to the pipeline.
- **State buckets readable by everyone in the platform team.** State contains secrets.

## AWS ↔ GCP

| Concern | Google Cloud | AWS |
|---|---|---|
| Reference landing zone | enterprise foundations blueprint (Terraform), Fabric FAST | Control Tower landing zone, Landing Zone Accelerator, AWS Organizations |
| Vending | project factory (Terraform module + requests) | Account Factory, Account Factory for Terraform (AFT) |
| Unit vended | project in a folder | account in an OU |
| Stage identity | stage SA, impersonated by the pipeline | role per stage, assumed by the pipeline (OIDC) |
| State | GCS backend (locking built in) | S3 backend (native lock file, or DynamoDB in older setups) |
| Kubernetes-native IaC | Config Connector, Config Controller | AWS Controllers for Kubernetes (ACK) |
| Managed Terraform runner | Infrastructure Manager | none first-party (Service Catalog Terraform products come close); HCP Terraform, Atlantis |
| Shared network attach | Shared VPC service project + subnet Network User | RAM share of subnets into the account |

## Check yourself

1. Why should the projects stage read folder IDs from stage 1's outputs instead of declaring
   the folders itself?
2. The pipeline's own identity holds Token Creator on four stage SAs. What does each stage
   SA need, and why is that better than one SA with all of it?
3. A request produces the project ID `exm-merchandising-recommendations-prd`. Where should
   the factory catch this, and what does a good error message say?
4. When is `google_project_iam_binding` the right choice, and why is it the wrong one in a
   factory?
5. What does `disable_on_destroy = false` protect against in a factory?
6. A team wants their Pub/Sub topics and buckets defined next to their Kubernetes manifests in
   their GitOps repo. Terraform stage 5 or Config Connector? Name one risk of the choice.

<details>
<summary>Answers</summary>

1. The org stage owns the folders; declaring them again means two states for one resource
   (fighting diffs, or a destroy in one stage deleting what the other relies on), and the
   projects stage's SA would need folder-admin rights it shouldn't have.
2. Only what its stage creates: the projects SA creates projects in three folders, links
   billing, sets project IAM; the networks SA manages the host projects; the org SA manages
   folders and policies. A compromise or a bad plan is limited to one stage, and approvals can
   differ per stage.
3. In the plan, with a precondition (or a validation) on the computed ID, before any
   resource is created. The message names the ID, the 30-character limit and what to shorten
   (team or app).
4. When one stack owns every member of that role on that resource and wants drift removed.
   A factory shares projects with other stacks (and with Google's service agents), so an
   authoritative resource removes grants it didn't make.
5. Removing an API from the request (or refactoring the resource address) would otherwise
   disable the API in a live project, breaking workloads that use it.
6. Config Connector fits GitOps and keeps the resources with the app. Risks: continuous
   reconciliation reverts emergency manual fixes; no plan to review side effects; the
   namespace's Google SA becomes a powerful identity to protect. Terraform keeps plan
   review but adds a second workflow for the team.

</details>

## The challenge

[challenge/](challenge/): the project factory "works", but it creates folders it doesn't own,
hard-codes the billing account, grants Editor, Owner and project-wide Token Creator, uses the
wrong Shared VPC grant, and accepts any request. Rewrite it to the contract so that a plan over
five requests (two held out, with different stage outputs) models exactly the right 73
resources, and four bad requests are refused with clear errors. Runs offline: no provider, no
credentials.

## Optional: on a real project ☁

Not graded. Needs an organization, a sandbox folder where you can create projects, and a
billing account you may link. Cost: an empty project costs nothing; a budget is free.

1. Copy the factory to a scratch root and replace each `terraform_data` with the real resource
   it models (`google_project`, `google_project_service`, ...), adding a `google` provider and
   the arguments the real resources need (the budget's are nested blocks; read its docs).
2. Point it at one sandbox request with your folder and billing account, `terraform plan`, and
   compare the real plan with the modelled one.
3. Apply, check the project, labels, budget and IAM in the console, and look for the Admin
   Activity audit entries the apply wrote (l06).
4. Teardown: set `deletion_policy = "DELETE"` for that project if needed, `terraform destroy`.
   The project goes to a 30-day pending-deletion state; its ID can't be reused.

## Further reading

- *Official Google Cloud Certified Professional Cloud Security Engineer Exam Guide*, 2nd ed.
  (Chowdhary, Kulkarni): ch 4 (project and folder design, one org, project per app per
  environment, creating projects as code).
- *Google Cloud for DevOps Engineers* (Madamanchi): ch 1 (infrastructure as code and the CI/CD
  services on Google Cloud).
- Enterprise foundations blueprint: <https://cloud.google.com/architecture/security-foundations>
  and its Terraform: <https://github.com/terraform-google-modules/terraform-example-foundation>
- Cloud Foundation Fabric (FAST): <https://github.com/GoogleCloudPlatform/cloud-foundation-fabric>
- Project factory module: <https://registry.terraform.io/modules/terraform-google-modules/project-factory/google/latest>
- GCS backend: <https://developer.hashicorp.com/terraform/language/backend/gcs>
- Google provider, impersonation and `user_project_override`: <https://registry.terraform.io/providers/hashicorp/google/latest/docs/guides/provider_reference>
- Config Connector: <https://cloud.google.com/config-connector/docs/overview>
- Infrastructure Manager: <https://cloud.google.com/infrastructure-manager/docs/overview>
