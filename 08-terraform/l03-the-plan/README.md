# l03 Reading and controlling the plan

By the end you can read a plan the way a reviewer must (every action and why Terraform chose
it), get the same facts from the plan's JSON form, choose the right tool when a plan isn't
what you want (`-refresh-only`, `-replace`, lifecycle settings, conditions), and treat a
saved plan as the artifact that gets reviewed and applied.

## Why it matters on a platform team

On a large estate a plan is the only thing between a PR and production. Platform teams
review dozens of plans a day, many of them long, and the dangerous line is usually one
`-/+` in the middle. Reading plans fast and correctly, knowing *why* Terraform wants to
replace something, and putting automated checks on the plan JSON are everyday skills. So is
knowing which flags are emergency tools (`-target`) and which belong in the normal workflow
(`-out`, `-detailed-exitcode`).

[f08](../../00-fundamentals/f08-terraform-mental-model/) covered what plan compares
(configuration, state, reality) and the action symbols. This lesson goes deeper.

## Concepts

### What `terraform plan` does

1. Read the configuration and the state, and take the state lock (unless `-lock=false`).
2. **Refresh**: ask each provider to read every resource in state and record what changed
   outside Terraform (drift). This updates an in-memory copy, not the stored state.
3. Build the **resource graph**: one node per resource instance, edges from references.
   Module boundaries disappear here: a resource in module B can be planned and later
   applied before one in module A if its own references allow it.
4. Walk the graph and, for each instance, ask the provider to plan the change: compare the
   configuration with the refreshed state and say whether the change can be made in place
   or needs replacement.
5. Print the result, or write it to a file with `-out`.

A plan made without `-out` is **speculative**: you can read it, but `apply` will plan again
and the world may have changed in between.

### Reading the text output

```
  # random_id.suffix must be replaced
+/- resource "random_id" "suffix" {
      ~ keepers     = { # forces replacement
          ~ "release" = "v1" -> "v2"
        }
      ...
  # random_pet.app will be replaced due to changes in replace_triggered_by
-/+ resource "random_pet" "app" {
  # terraform_data.deployment will be updated in-place
  ~ resource "terraform_data" "deployment" {

Plan: 2 to add, 2 to change, 2 to destroy.
```

- The `# ...` line says **what** and usually **why**: `will be created`, `will be updated
  in-place`, `must be replaced`, `will be destroyed`, `has moved to`, `will be imported`,
  `will be replaced due to changes in replace_triggered_by`, `is tainted, so must be
  replaced`, `will be replaced, as requested`.
- Inside a block, `# forces replacement` marks the argument that the provider can't change
  in place. That's the line to find when you didn't expect a replace.
- `(known after apply)` means the value is computed during apply. Values that depend on it
  are unknown too, which is why one replaced resource often makes its dependents show `~`.
- `(sensitive value)` hides a value in the output. It's still in the plan file and state.
- The summary counts a replacement as one add **and** one destroy. `2 to add, 0 to change,
  2 to destroy` can be two replacements, not four separate changes.
- `Note: Objects have changed outside of Terraform` before the plan lists drift found during
  refresh. Read it: it explains changes in the plan that your code didn't cause.

### The plan as JSON

```bash
terraform plan -out=plan.out
terraform show -json plan.out > plan.json
```

`terraform show -json PLANFILE` is the stable, documented, machine-readable form. Its main
parts:

| Key | What it holds |
|---|---|
| `format_version` | version of the JSON format |
| `resource_changes[]` | one entry per resource instance the plan considered |
| `resource_drift[]` | changes found outside Terraform during refresh |
| `output_changes` | root output changes |
| `planned_values` | what every resource and output will look like after apply |
| `prior_state` | the refreshed state the plan started from |
| `configuration` | a summary of the configuration: module calls, expressions, variables |
| `checks` | results of `check` blocks and conditions |
| `applyable`, `errored` | whether the plan can be applied (recent versions) |

Each `resource_changes` entry has:

```json
{
  "address": "random_pet.app",
  "mode": "managed",
  "type": "random_pet",
  "name": "app",
  "previous_address": "random_pet.old_name",
  "action_reason": "replace_by_triggers",
  "change": {
    "actions": ["delete", "create"],
    "before": { "...": "values from the refreshed state" },
    "after":  { "...": "planned values, null for a delete" },
    "after_unknown": { "...": "true for each value known only after apply" },
    "replace_paths": [["length"]],
    "importing": { "id": "..." }
  }
}
```

`change.actions` is the action as a list:

| `actions` | Meaning |
|---|---|
| `["no-op"]` | nothing (a pure `moved` shows as no-op with a `previous_address`) |
| `["create"]`, `["update"]`, `["delete"]` | as named |
| `["delete", "create"]` | replace, destroy first (the default) |
| `["create", "delete"]` | replace, create first (`create_before_destroy`) |
| `["read"]` | a data source read during apply |
| `["forget"]` | a `removed` block with `destroy = false` (1.7+) |

`action_reason` says **why**. The ones you will see most:

| Reason | Cause |
|---|---|
| `replace_because_cannot_update` | a changed argument forces replacement (see `replace_paths`) |
| `replace_because_tainted` | the instance is tainted (a failed create, or `terraform taint`) |
| `replace_by_request` | `-replace=ADDR` on the command line |
| `replace_by_triggers` | `replace_triggered_by` fired |
| `delete_because_no_resource_config` | the resource block was removed from the code |
| `delete_because_each_key` | the `for_each` key no longer exists |
| `delete_because_count_index` | the `count` index is out of range |
| `delete_because_no_module` | the module call or module instance was removed |
| `read_because_dependency_pending` | a data source waits for a resource being changed |

Gating on the JSON is the robust way to automate review. The text output changes between
versions; the JSON format is versioned and documented.

```bash
# every change that destroys something, with its reason
jq -r '.resource_changes[]
       | select(.change.actions | index("delete"))
       | "\(.address)  \(.change.actions | join(","))  \(.action_reason // "")"' plan.json
```

### Plan modes and flags

- **Normal plan**: make reality match the configuration.
- **`-destroy`**: plan to destroy everything in state. `terraform destroy` is
  `terraform apply -destroy`.
- **`-refresh-only`**: update state to match reality and change nothing else. Use it to
  *accept* drift you agree with, or to see drift without the code changes mixed in.
  `terraform apply -refresh-only` shows what it will record and asks first. The old
  `terraform refresh` does the same with no review; with expired credentials it can even
  decide resources are gone and drop them from state. Don't use it.
- **`-replace=ADDR`** (repeatable): force replacement of one instance, inside a reviewable
  plan. It replaces the old `terraform taint`, which marked state immediately with no plan.
  Quote the address: `-replace='google_compute_instance.bastion["europe-west1"]'`.
- **`-target=ADDR`**: plan only that resource and what it depends on. Terraform warns
  `Resource targeting is in effect` and means it. The rest of the configuration is ignored,
  so the plan doesn't show the whole picture and state can be left half-converged.
  Acceptable for recovering from an emergency; never part of a normal workflow. A root
  module that needs targeted applies to work at all is too big: split it (l04).
- **`-refresh=false`**: skip refresh. Faster, but plans against stale state and can fail at
  apply.
- **`-lock=false`**: don't take the state lock. Only for speculative, read-only plans (a
  PR preview), never for an apply.
- **`-detailed-exitcode`**: exit `0` no changes, `1` error, `2` changes present. This is
  how drift detection jobs and "is the plan clean?" checks work.
- **`-var`, `-var-file`, `-input=false`**: in CI always set `-input=false` so a missing
  variable is an error instead of a hung prompt. Precedence, highest first: `-var` and
  `-var-file` in command-line order (later wins), `*.auto.tfvars` (lexical order),
  `terraform.tfvars.json`, `terraform.tfvars`, `TF_VAR_name` environment variables, the
  default.
- **`-parallelism=N`** (default 10): how many operations run at once. Lower it if a cloud
  API rate-limits you.

### The saved plan is the review artifact

```bash
terraform plan -input=false -out=plan.out
terraform show -no-color plan.out > plan.txt      # for humans
terraform show -json plan.out > plan.json         # for checks
# ... review, automated gates ...
terraform apply -input=false plan.out              # exactly what was reviewed, no prompt
```

- `apply PLANFILE` applies exactly that plan. If the state changed since the plan was made,
  Terraform refuses with `Saved plan is stale` instead of doing something nobody reviewed.
- The plan file is tied to the Terraform version, provider versions and configuration it
  was made with: run apply in the same job image and directory.
- **A plan file contains every value it might write, secrets included, in clear text.**
  Store it like state: short retention, restricted access.
- `plan` then `apply -auto-approve` (without the file) does **not** apply what was
  reviewed: apply makes a fresh plan.

### lifecycle: changing how Terraform acts

```hcl
resource "google_compute_instance_template" "web" {
  name_prefix = "web-"          # a unique name, so two can coexist
  # ...
  lifecycle {
    create_before_destroy = true
  }
}
```

- **`create_before_destroy`**: replace by creating the new object first, then destroying
  the old one (`+/-`). Needed for things that must not have a gap, like an instance
  template a managed instance group points at. It fails when the name must be unique and is
  fixed: the new object can't be created while the old one still holds the name. Use
  `name_prefix` or a random suffix.
- **`prevent_destroy`**: any plan that would destroy the instance errors with `Instance
  cannot be destroyed`. It is weaker than it looks: it must be a literal (it can't be on in
  prod and off in dev), it blocks legitimate teardown, and it disappears the moment someone
  deletes the resource block, which is the most common way things get destroyed. Real
  protection lives in the cloud (`deletion_protection` on GKE clusters and Cloud SQL,
  bucket retention policies, IAM) and in plan gates.
- **`ignore_changes = [attr, ...]`**: don't propose changes to these attributes when they
  differ. Use it for values something else legitimately manages: a node pool's
  `node_count` under the cluster autoscaler, labels a controller adds, an image ID that a
  separate rollout process bumps. `ignore_changes = all` makes the resource create-only;
  drift is then never corrected.
- **`replace_triggered_by = [ref, ...]`**: replace this resource when the referenced
  resource (or one of its attributes) changes. It must reference a resource, not a variable;
  route a variable through `terraform_data` to make it a trigger:

  ```hcl
  resource "terraform_data" "release" {
    input = var.release
  }

  resource "google_compute_instance" "worker" {
    # ...
    lifecycle {
      replace_triggered_by = [terraform_data.release]
    }
  }
  ```

All `lifecycle` arguments must be known when planning starts; they can't depend on values
computed during apply.

### Conditions: preconditions, postconditions and check blocks

Validation (l01) checks one variable's value. Conditions check assumptions anywhere:

```hcl
data "google_compute_network" "shared" {
  name    = var.network_name
  project = var.host_project
}

resource "google_container_cluster" "main" {
  # ...
  network = data.google_compute_network.shared.self_link

  lifecycle {
    precondition {
      condition     = var.environment != "prod" || var.release_channel == "STABLE"
      error_message = "Production clusters must use the STABLE release channel."
    }
    postcondition {
      condition     = self.private_cluster_config[0].enable_private_nodes
      error_message = "The cluster must have private nodes."
    }
  }
}

check "api_health" {
  data "http" "health" {
    url = "https://status.example.com/healthz"
  }
  assert {
    condition     = data.http.health.status_code == 200
    error_message = "The status endpoint did not return 200."
  }
}
```

- A **`precondition`** is checked before the resource is planned. A failure is an error
  (`Resource precondition failed`) and stops the run.
- A **`postcondition`** is checked after the resource is planned (if the value is known) or
  after it's applied, and can use `self`. It's how a module guarantees something about what
  it built.
- Outputs can have preconditions too: a module refuses to return a value that breaks its
  promise.
- A **`check` block** (Terraform 1.5+) runs at the end of plan and apply, and a failure is
  only a **warning**. It can contain its own scoped data source. Use it for continuous
  assertions ("the endpoint is healthy", "the certificate has 30 days left") that shouldn't
  block a deploy.

### Common plan problems and what they mean

- **Cascading replacement.** One `forces replacement` (a subnet's CIDR, a node pool's
  machine type) replaces the resource, and every resource that depends on its ID shows a
  change too. Look for the first `# forces replacement` in dependency order.
- **Perpetual diff.** A plan that's never clean after apply: an impure function
  (`timestamp()`, `uuid()`) in an argument, or the provider normalising a value you wrote
  in another form (case, order, `"1"` versus `1`). Match the API's form.
- **`Cycle:`** Two resources refer to each other through some chain. Break the loop by
  feeding the shared value from a variable or local.
- **`count`/`for_each` unknown at plan time.** The keys depend on apply-time values. Key on
  input data (l01); don't fix it with a targeted apply.
- **Unexpected destroy after a refactor.** An address changed. `moved` (l02).

## Try it

Local providers only. Work in an empty directory. Create `main.tf`:

```hcl
terraform {
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

variable "release" {
  type    = string
  default = "v1"
}

variable "replicas" {
  type    = number
  default = 2
}

resource "terraform_data" "release" {
  input = var.release
}

resource "random_id" "suffix" {
  byte_length = 4
  keepers = {
    release = var.release
  }
  lifecycle {
    create_before_destroy = true
  }
}

resource "random_pet" "app" {
  length = 2
  lifecycle {
    replace_triggered_by = [terraform_data.release]
  }
}

resource "terraform_data" "deployment" {
  input = {
    name     = "app-${random_id.suffix.hex}"
    replicas = var.replicas
  }
  lifecycle {
    precondition {
      condition     = var.replicas >= 2
      error_message = "Production deployments need at least two replicas."
    }
  }
}
```

**1. Apply, then read a plan with three kinds of replacement reasons.**

```bash
terraform init
terraform apply -auto-approve
terraform plan -var release=v2 -out=plan.out
terraform show -json plan.out | jq -c '.resource_changes[]
  | {address, actions: .change.actions, reason: .action_reason}'
```

Expect `random_id.suffix` with `["create","delete"]` and
`replace_because_cannot_update` (keepers force replacement; `create_before_destroy` flips
the order), `random_pet.app` with `["delete","create"]` and `replace_by_triggers`, and two
`["update"]`s with no reason.

**2. Replace on request.**

```bash
terraform plan -replace='random_pet.app' -out=plan.out
terraform show -json plan.out | jq -r '.resource_changes[] | select(.change.actions != ["no-op"]) | .action_reason'
```

Expect `replace_by_request`.

**3. A failing precondition.**

```bash
terraform plan -var replicas=1
```

Expect `Error: Resource precondition failed` with your message.

**4. Exit codes for automation.**

```bash
terraform plan -detailed-exitcode > /dev/null; echo $?
terraform plan -detailed-exitcode -var replicas=3 > /dev/null; echo $?
```

Expect `0`, then `2`.

**5. A stale saved plan.** Make a plan file, change state with an apply, then try to apply
the old plan:

```bash
terraform plan -var replicas=3 -out=old.out
terraform apply -auto-approve -var replicas=4
terraform apply old.out
```

Expect `Saved plan is stale`.

## Common mistakes

- **Reading only the summary line.** `Plan: 1 to add, 0 to change, 1 to destroy` is a
  replacement. Find the `-/+` and its `# forces replacement`.
- **Applying something other than what was reviewed.** `plan` in the PR, then
  `apply -auto-approve` in the deploy job, re-plans. Save the plan and apply the file.
- **Plan files as public CI artifacts.** They contain secrets.
- **`-target` as a workflow.** It hides changes and leaves state partially converged.
- **`terraform refresh` to "fix" a plan.** It writes whatever it finds without review. Use
  `apply -refresh-only`.
- **`prevent_destroy` as the only protection.** It vanishes with the resource block. Use
  cloud-side deletion protection and a plan gate too.
- **`ignore_changes` to silence a diff you don't understand.** You may be hiding real drift.
- **`create_before_destroy` with a fixed unique name.** The create fails because the name
  is taken.

## AWS ↔ GCP

| Concern | AWS | GCP |
|---|---|---|
| Cloud-side delete protection | `deletion_protection` on RDS, `termination protection` on EC2, S3 Object Lock | `deletion_protection` on GKE clusters and Cloud SQL, bucket retention policies and holds |
| Typical `ignore_changes` | ASG `desired_capacity`, tags added by other tools | node pool `node_count` (autoscaler), labels added by controllers, `min_master_version` with auto-upgrade |
| Typical create-before-destroy | launch templates, ACM certificates | instance templates, SSL certificates |
| Typical hidden dependency (`depends_on`) | NAT gateway before private instances pull images | `google_project_service` (API enablement) before anything that uses the API |

## Check yourself

1. A plan says `Plan: 3 to add, 0 to change, 3 to destroy`. What is the most likely
   shape of the change, and where do you look next?
2. What's the difference between `["delete","create"]` and `["create","delete"]`, and
   what makes Terraform choose the second?
3. Why is `-replace` preferred over `terraform taint`?
4. When is `-target` the right tool?
5. A deploy job runs `terraform plan` in one step and `terraform apply -auto-approve` in the
   next. What's wrong?
6. When would you use a `check` block rather than a `precondition`?

<details>
<summary>Answers</summary>

1. Three replacements (each counts as one add and one destroy). Look for the `-/+` or
   `+/-` blocks and the `# forces replacement` argument in each, or `action_reason` and
   `replace_paths` in the JSON.
2. The first destroys the old object, then creates the new one (the default); the second
   creates the replacement first. `lifecycle { create_before_destroy = true }` on the
   resource (or on something that depends on it) selects the second.
3. `-replace` puts the replacement in a plan you can review and apply as a unit. `taint`
   changed state immediately, with no preview, and the next plan of *anyone* would replace
   the resource.
4. Recovery and debugging: getting out of a broken state, or applying one urgent fix when
   the rest of the configuration can't be applied yet. Not routine work, and never as a
   way to apply a configuration in stages.
5. The apply makes a new plan, so what's applied may differ from what was reviewed if
   anything changed in between. Save the plan with `-out` and apply that file; Terraform
   refuses it if it has gone stale.
6. When a failure should warn but not block: ongoing health or expiry assertions. A
   precondition is a hard stop for an assumption the resource can't be created without.

</details>

## Practice more

- [drills/c1-terraform-blast-radius](../drills/c1-terraform-blast-radius/): the plan wants
  to destroy and recreate everything.
- [drills/c2-terraform-perpetual-diff](../drills/c2-terraform-perpetual-diff/): the plan is
  never clean.
- [drills/c3-terraform-refactor-destroys](../drills/c3-terraform-refactor-destroys/): the
  tidy-up that wants to delete production.
- [drills/c4-terraform-dependency-order](../drills/c4-terraform-dependency-order/): works
  for everyone who has already run it.
- [drills/c7-terraform-invalid-for-each](../drills/c7-terraform-invalid-for-each/): adding
  one item to a list breaks the plan.

## Further reading

- *Terraform in Depth* (Hafner): ch. 5 "The Terraform Plan" (and ch. 2 for `lifecycle`).
- `terraform plan` command and its options:
  <https://developer.hashicorp.com/terraform/cli/commands/plan>
- JSON output format (plan representation, `action_reason`):
  <https://developer.hashicorp.com/terraform/internals/json-format>
- `lifecycle` meta-argument:
  <https://developer.hashicorp.com/terraform/language/meta-arguments/lifecycle>
- Custom conditions (preconditions, postconditions):
  <https://developer.hashicorp.com/terraform/language/expressions/custom-conditions>
- `check` blocks: <https://developer.hashicorp.com/terraform/language/checks>
- Variable definition precedence:
  <https://developer.hashicorp.com/terraform/language/values/variables#variable-definition-precedence>
- Running Terraform in automation:
  <https://developer.hashicorp.com/terraform/tutorials/automation/automate-terraform>
