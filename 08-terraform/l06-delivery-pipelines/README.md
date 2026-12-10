# l06 Delivery pipelines: plan, approve, apply, promote

By the end you can design a Terraform delivery pipeline that applies exactly what was
reviewed, promotes one module version through dev, stage and prod, authenticates to the
cloud without long-lived keys, runs one apply per state at a time, notices drift, and keeps
secrets out of the build log.

## Why it matters on a platform team

On a platform team, almost nobody runs `terraform apply` from a laptop. Changes go through a
pipeline, and the pipeline is what makes Terraform safe or dangerous at scale: it decides
whether the plan someone approved is the plan that runs, whether a failure in stage stops
prod, and whether a cloud credential sits in a CI variable for years. When a multi-region
estate changes dozens of times a day, those properties have to come from the pipeline's
design, not from people being careful.

## Concepts

### CI is not CD

The gate from l05 is **continuous integration**: every change is checked before it merges,
so `main` is always in a usable state. **Continuous delivery** is the other half: changing the
real environments, often and safely. For infrastructure, every `apply` is a deployment. It
changes live systems and writes a new version of the state.

A deployer needs things a check job doesn't:

- **Credentials** that can change the environment, and **network reach** to it (private
  clusters and private service endpoints need a runner inside the network).
- **Patience.** Some applies take an hour (a managed database, a cluster upgrade).
- **Ordering.** One apply per state at a time, in the order the changes merged.

### Plan, review, apply: the saved plan

`terraform plan -out=tfplan` writes the plan to a file: the actions, the values it will
write, the variables it was made with, and a fingerprint of the state it was made from (the
state's **lineage**, a unique ID created with the state, and **serial**, a counter that goes
up on every write that changes it).

`terraform apply tfplan` applies that file and nothing else. It doesn't re-plan, so what
runs is what was reviewed. Before it starts, Terraform compares the plan's state
fingerprint with the current state. If someone applied anything to that state since the
plan was made, it refuses:

```
Error: Saved plan is stale

The given plan file can no longer be applied because the state was changed by
another operation after the plan was created.
```

That is the safety net, and it only works if the pipeline actually applies the saved file.
A pipeline that runs `apply -auto-approve` at apply time makes a *new* plan, which may differ
from the one approved in the pull request.

The usual shape:

1. On the pull request: `plan` per affected root, post the summary (l05), store the plan file
   as a short-lived, access-controlled artifact.
2. Approval: a reviewer approves the PR and, for protected environments, the deployment
   itself (GitHub environments with required reviewers, GitLab protected environments, an
   Atlantis `apply` comment by an allowed user).
3. Apply the stored plan file. If it is stale, plan again and get a fresh approval.

Note that a stale plan doesn't need a *conflicting* change. Any write to the state makes it
stale, which is what you want: the reviewer approved a diff against a state that no longer
exists.

### Environments: directories, workspaces, promotion

Two common ways to have several copies of the same infrastructure:

- **Workspaces.** One configuration directory, several named states
  (`terraform workspace new stage`). The code is identical for every environment at any
  moment; only variables (`terraform.workspace`, `-var-file=stage.tfvars`) differ. With the
  local backend the states live in `terraform.tfstate.d/<name>/`; remote backends use a
  prefix per workspace.
- **A root module per environment.** `envs/dev/`, `envs/stage/`, `envs/prod/`, each a thin
  `main.tf` that calls the shared module with that environment's values, with its own
  backend configuration and its own state.

The difference that matters is **promotion**. With workspaces, a change to `main` changes
every environment's code at once; you can only stage a rollout through variables. With a
root per environment, each environment pins a **module version**:

```hcl
module "app" {
  source  = "app.terraform.io/example-org/app/google"   # or a git URL with ?ref=v1.8.0
  version = "1.8.0"
  env     = "stage"
}
```

Promotion is then a small pull request that bumps `version` in `envs/stage`, and later in
`envs/prod`. Prod runs the exact module code that stage has been running, and rolling back
is reverting that one line. Large estates usually also split by **region** and by
**component** (network, cluster, app), so a single state stays small: fewer resources per
plan, a smaller blast radius, and shorter lock times.

Workspaces still suit short-lived copies: a per-pull-request test environment that is
created and destroyed.

### One apply per state: locking and queuing

A remote backend **locks** the state for every operation that might write it (the GCS
backend natively; S3 with `use_lockfile = true`, or DynamoDB in older setups). A second run
waits (`-lock-timeout=5m`) or fails with `Error acquiring the state lock`.

The lock prevents two applies from interleaving their writes. It does **not** prevent the
logical race: Alice's run applies a plan made before Bob's change merged and reverts it,
because each run took the lock in turn. The cure is in the pipeline:

- Serialize per state: one deployment job per environment at a time, in merge order
  (GitHub Actions `concurrency:` groups, GitLab `resource_group`, Atlantis's per-directory
  locks, HCP Terraform's run queue per workspace).
- Apply only from `main` (or from the merged PR), never from feature branches or laptops.
- Saved plans, so an out-of-order apply fails as stale instead of quietly reverting.

### Credentials: OIDC and Workload Identity Federation

The worst pipeline credential is a long-lived key in a CI variable: a GCP service account
JSON key or an AWS access key that never expires, can be copied, and is used from anywhere.
Modern CI systems issue each job a short-lived **OIDC token**: a signed JSON Web Token whose
claims say which repository, branch, workflow and environment the job is running for. The
cloud trusts the CI system's token issuer and exchanges the token for short-lived cloud
credentials.

On **GCP** this is **Workload Identity Federation**: a workload identity pool with an OIDC
provider for the CI issuer, an **attribute condition** that limits which tokens are
accepted, and a binding that lets matching identities impersonate a service account:

```hcl
resource "google_iam_workload_identity_pool" "ci" {
  workload_identity_pool_id = "ci"
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.ci.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  attribute_mapping = {
    "google.subject"        = "assertion.sub"
    "attribute.repository"  = "assertion.repository"
    "attribute.environment" = "assertion.environment"
  }
  # Without this, any repository on github.com could use the pool.
  attribute_condition = "assertion.repository == 'example-org/infra-live'"
  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account_iam_member" "deployer" {
  service_account_id = google_service_account.deployer.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.ci.name}/attribute.environment/prod"
}
```

and in the workflow:

```yaml
permissions:
  id-token: write      # lets the job request an OIDC token
  contents: read
steps:
  - uses: google-github-actions/auth@v2
    with:
      workload_identity_provider: projects/123456789/locations/global/workloadIdentityPools/ci/providers/github
      service_account: deployer@example-project.iam.gserviceaccount.com
```

On **AWS** the same idea is an IAM OIDC identity provider for the issuer plus a role whose
trust policy has `sts:AssumeRoleWithWebIdentity` with conditions on
`token.actions.githubusercontent.com:aud` (`sts.amazonaws.com`) and `...:sub` (for example
`repo:example-org/infra-live:environment:prod`); the workflow uses
`aws-actions/configure-aws-credentials` with `role-to-assume`.

The conditions are the whole security model. A trust with no repository or environment
condition lets every repository on the CI service obtain your credentials. Give plan jobs
and apply jobs different identities: plan on a pull request needs read access, apply on
`main` in the `prod` environment needs write access.

### Drift detection

**Drift** is a difference between the real resources and the state, made outside Terraform
(a console edit, another tool, an emergency fix). Terraform finds it only when someone runs
a plan. A delivery system that only plans when code changes never sees it, so platforms run
a **scheduled plan** per root:

```bash
terraform plan -refresh-only -detailed-exitcode -input=false
```

`-detailed-exitcode` changes the meaning of the exit code: `0` no changes, `1` error, `2`
changes present. `-refresh-only` limits the question to "does reality still match state?",
so a merged-but-unapplied code change doesn't look like drift. (A plain
`plan -detailed-exitcode` answers the broader "would an apply change anything?", which is
also worth alerting on.)

Most teams **detect and alert** (a ticket or a chat message with the plan) and leave the
correction to a reviewed apply. Automatic correction can undo a deliberate emergency fix.

### Secrets in pipelines

Where secrets leak in a Terraform pipeline:

- **Plan and apply output.** Values marked `sensitive` print as `(sensitive value)`.
  Anything wrapped in `nonsensitive()`, or derived from a secret by a function that drops
  the mark, prints in full.
- **Shell tracing.** `set -x` prints every command with its arguments. A pipeline that
  passes `-var "token=$TOKEN"` publishes the token. Pass secrets as environment variables
  (`TF_VAR_token`), which tracing doesn't print, and avoid `set -x` in deploy scripts.
- **`terraform output`.** `-raw` and `-json` print sensitive outputs in clear text by design.
- **Plan files and plan JSON.** They contain every value, including sensitive variables,
  in plain text. Store plan artifacts with the same access controls as state, and delete
  them after apply.
- **State**, always (f08).

Newer Terraform versions can keep some secrets out of plan and state entirely:

- An **ephemeral** variable (`ephemeral = true`, Terraform 1.10 and later) or ephemeral
  resource (for example `ephemeral "google_secret_manager_secret_version"`, or
  `ephemeral "random_password"`) exists only during one run. Terraform refuses to store it
  in a normal resource argument:
  `Ephemeral values are not valid for "input", because it is not a write-only attribute and
  must be persisted to state.`
- A **write-only argument** (Terraform 1.11 and later), such as `secret_data_wo` on a
  Secret Manager secret version or `password_wo` on an AWS database, accepts an ephemeral
  value, sends it to the provider, and never stores it. Check the provider documentation for
  which resources have them.

### Where the pipeline runs: Atlantis, HCP Terraform, Actions

| Pattern | How it works | You still own |
|---|---|---|
| GitHub Actions / GitLab CI | Your workflow runs `plan` on PRs and `apply` on merge, with `concurrency` groups and environment approvals | plan storage, queuing per state, drift schedules |
| Atlantis | Self-hosted server; comments `atlantis plan` / `atlantis apply` on the PR; locks each directory while a PR has a plan | running and securing the server (it holds the credentials) |
| HCP Terraform / Terraform Enterprise | Workspaces with remote runs, a run queue per workspace, policy checks, drift detection, state storage | workspace layout, policy, cost |
| Spacelift, env0, Scalr and similar | Hosted platforms with stacks, policies (often OPA), drift detection, OIDC to clouds | the same design decisions |

Whatever the tool, check the same properties: saved plans, one run per state, approvals for
protected environments, OIDC with tight conditions, drift detection, and no secrets in
logs. If you self-host the deployer, keep it out of the infrastructure it manages, so an
outage there doesn't also take away the tool you'd use to fix it.

## Try it

Local providers only. You need network access to the registry once, for `hashicorp/local`.

**1. A tiny environment.** In an empty directory, `main.tf`:

```hcl
terraform {
  required_providers {
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

variable "token" {
  type      = string
  sensitive = true
}

variable "replicas" {
  type    = number
  default = 1
}

resource "local_file" "conf" {
  filename = "${path.module}/out/app.conf"
  content  = "replicas=${var.replicas}\n"
}

resource "local_sensitive_file" "secret" {
  filename = "${path.module}/out/secret.env"
  content  = "TOKEN=${var.token}\n"
}
```

```bash
export TF_VAR_token=demo-secret-123
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

The plan shows `(sensitive value)` for the secret file's content, and the token never
appears in the output.

**2. The plan file holds the secret anyway.**

```bash
terraform plan -var replicas=2 -out=tfplan
terraform show -json tfplan | jq -r '.variables.token.value'
```

Prints `demo-secret-123`. Whoever can read the plan artifact can read the token.

**3. A stale plan.** The plan from step 2 is saved. Now someone else changes the state:

```bash
terraform apply -auto-approve -var replicas=3
terraform apply tfplan
```

The second command fails with `Error: Saved plan is stale`. Nothing from the old plan ran.

**4. Drift.** Edit the file behind Terraform's back, then ask:

```bash
echo "replicas=50" > out/app.conf
terraform plan -refresh-only -detailed-exitcode -var replicas=3; echo "exit $?"
```

Expect `local_file.conf has been deleted` under "Objects have changed outside of
Terraform", and `exit 2`. (The local provider treats a file whose content no longer matches
as gone.) The check changed nothing: `cat out/app.conf` still says 50.

**5. Workspaces.**

```bash
terraform workspace new stage
terraform workspace list
terraform apply -auto-approve -var replicas=2
ls terraform.tfstate.d/
```

The `stage` workspace has its own state in `terraform.tfstate.d/stage/`, but the same
`out/app.conf` path, so it just overwrote the default workspace's file. That is the kind of
collision a real configuration avoids by putting `terraform.workspace` into names.
Clean up with `terraform workspace select default`.

**6. Ephemeral values refuse to be stored.** Add:

```hcl
variable "session" {
  type      = string
  ephemeral = true
  default   = "x"
}

resource "terraform_data" "bad" {
  input = var.session
}
```

`terraform validate` fails with `Invalid use of ephemeral value`. Delete the two blocks.

## Common mistakes

- **Re-planning at apply time.** `apply -auto-approve` in the deploy job applies a new plan
  nobody reviewed. Apply the saved file.
- **Carrying on after a failure.** A loop over environments without `set -e` or an exit
  check applies prod after stage failed.
- **Relying on the state lock for ordering.** It prevents interleaved writes, not stale
  intentions. Serialize runs per state and apply saved plans.
- **OIDC trust without conditions.** A workload identity provider with no
  `attribute_condition`, or an AWS trust policy without a `sub` condition, lets any
  repository on the CI service in.
- **`set -x` plus `-var secret=...`.** The trace prints the secret. Use `TF_VAR_*`.
- **`nonsensitive()` for debugging, left in.** The apply output then prints the value on
  every run.
- **Plan files kept forever.** They hold secrets in plain text. Short retention, restricted
  access, deleted after apply.
- **Auto-correcting drift.** It can revert the emergency fix that kept production up.
- **One state for everything.** Every plan reads every resource, every lock blocks
  everyone, and every apply can break everything.

## Practice more

- [drills/c8-terraform-secret-in-logs](../drills/c8-terraform-secret-in-logs/): a database
  password in the build log; find every place it leaks.
- [drills/c6-terraform-state-locked](../drills/c6-terraform-state-locked/): every pipeline run
  fails to get the state lock.

## AWS ↔ GCP

| Concern | AWS | GCP |
|---|---|---|
| CI to cloud without keys | IAM OIDC provider + role trust policy (`AssumeRoleWithWebIdentity`, conditions on `aud`/`sub`) | Workload Identity Federation: pool + OIDC provider + `attribute_condition`, `roles/iam.workloadIdentityUser` on a service account |
| Action in GitHub Actions | `aws-actions/configure-aws-credentials` (`role-to-assume`) | `google-github-actions/auth` (`workload_identity_provider`, `service_account`) |
| State backend and lock | `s3` backend, `use_lockfile = true` | `gcs` backend, locking built in |
| Secrets for Terraform to read | Secrets Manager, SSM Parameter Store | Secret Manager (`google_secret_manager_secret_version`, ephemeral variant) |
| Write-only secret argument (example) | `aws_db_instance.password_wo` | `google_secret_manager_secret_version.secret_data_wo` |
| Separation between environments | one AWS account per environment (Organizations) | one project per environment, under folders |

## Check yourself

1. Why must the deploy job apply the saved plan file rather than run `apply -auto-approve`?
2. A saved plan for stage is rejected as stale, but nobody changed anything stage depends on.
   What happened, and what should the pipeline do next?
3. State locking is on. How can two pipeline runs still undo each other's work?
4. You promote with workspaces and `-var-file` per environment. What can't you do that a
   root-per-environment layout with pinned module versions can?
5. What makes a Workload Identity Federation setup unsafe even though there are no keys?
6. List four places a secret can end up when Terraform handles it in CI.

<details>
<summary>Answers</summary>

1. `apply -auto-approve` makes a new plan from the current code and state and applies it
   immediately. It may differ from the plan the reviewer approved (new commits, changed
   state, drift). The saved file is exactly what was reviewed, and Terraform refuses it if
   the state moved on.
2. Something wrote to stage's state after the plan was made: another pipeline run, a manual
   apply, a `state mv`, even an apply that only refreshed attributes. Any write changes the
   serial. The pipeline should stop, re-plan, and get the new plan approved.
3. Locks serialize *operations*, not *intentions*. Run A applies a plan made before run B's
   change merged; each takes the lock in turn, and A's apply reverts B's change. Serialize
   per state in merge order and apply saved plans (which would be stale).
4. Roll a change out to one environment at a time. With workspaces every environment runs
   the same code revision; with pinned versions stage can run 1.9.0 while prod stays on
   1.8.0, and promotion and rollback are one-line changes.
5. Missing or loose conditions: no `attribute_condition` (or AWS `sub` condition), or one
   that matches any branch, so any repository, fork or branch can get the deployer's
   credentials. Also a single identity for plan and apply, so pull-request jobs can write
   to prod.
6. Any four of: plan/apply output (if not marked sensitive, or wrapped in `nonsensitive`),
   shell traces (`set -x` with `-var`), `terraform output -raw/-json`, the saved plan file
   and its JSON, the state, files written by resources, CI artifacts and caches.

</details>

## The challenge

[challenge/README.md](challenge/README.md): rewrite a promotion pipeline over three
environments so that it applies only saved plans, refuses stale ones, stops at the first
failure, detects drift, runs one at a time, and never prints a secret.

## Further reading

- *Terraform in Depth* (Hafner), ch. 8 "Continuous delivery and deployment".
- Running Terraform in automation:
  <https://developer.hashicorp.com/terraform/tutorials/automation/automate-terraform>
- `terraform plan` (`-out`, `-detailed-exitcode`, `-refresh-only`):
  <https://developer.hashicorp.com/terraform/cli/commands/plan>
- `terraform apply` with a saved plan:
  <https://developer.hashicorp.com/terraform/cli/commands/apply>
- Workspaces: <https://developer.hashicorp.com/terraform/language/state/workspaces>
- State locking: <https://developer.hashicorp.com/terraform/language/state/locking>
- Ephemeral values and write-only arguments:
  <https://developer.hashicorp.com/terraform/language/manage-sensitive-data>
- Workload Identity Federation with deployment pipelines:
  <https://cloud.google.com/iam/docs/workload-identity-federation-with-deployment-pipelines>
- GitHub Actions OIDC: <https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/about-security-hardening-with-openid-connect>
- Atlantis: <https://www.runatlantis.io/docs/>
