# f08 Terraform mental model

By the end you can predict what `terraform plan` will do before you run it, explain every
`+`, `-` and `-/+` it prints, refactor a configuration without recreating anything, and say
exactly where a secret ends up when Terraform touches it.

## Why it matters on a platform team

Terraform is usually the most dangerous tool a platform engineer runs: one `apply` can
replace a database or a cluster. The safety comes from reading plans correctly and from
understanding state, which is what Terraform believes exists. Most Terraform incidents are
a gap between that belief and reality, or a refactor that changed resource addresses
without telling Terraform.

## Concepts

### Configuration, providers and the core

Terraform has three parts:

- **Your configuration**: `.tf` files in one directory, the **root module**, plus any
  modules it calls.
- **Terraform core**: the `terraform` binary. It parses configuration, reads and writes
  state, builds the dependency graph and decides what to do. It knows nothing about AWS,
  GCP or files.
- **Providers**: separate plugin programs (`hashicorp/aws`, `hashicorp/google`,
  `hashicorp/local` ...) that core starts as child processes and talks to over gRPC. A
  provider knows the schema of its resources and how to create, read, update and delete
  them through some API.

`terraform init` downloads the providers your configuration needs into `.terraform/` and
records the exact versions and checksums in `.terraform.lock.hcl`. Commit the lock file:
it's what makes every machine and CI run use the same provider build.

### Resources and data sources

- A **resource** (`resource "aws_s3_bucket" "logs" {}`) is something Terraform **manages**:
  creates, updates and destroys. It is recorded in state.
- A **data source** (`data "aws_caller_identity" "me" {}`) is something Terraform only
  **reads**, every plan, to use its attributes elsewhere. Terraform never changes it. Data
  sources are read during plan, unless their arguments depend on values not known until
  apply; then they are read during apply.

Every resource has an **address**: `aws_s3_bucket.logs`, or with modules and repetition,
`module.storage.aws_s3_bucket.logs["eu"]`. The address is the resource's identity in state.
Change the address and, as far as Terraform is concerned, you deleted one thing and wrote a
new one.

### The dependency graph

Terraform builds a graph from **references**. If resource B uses `aws_vpc.main.id`, B
depends on the VPC, so the VPC is created first and destroyed last. You rarely need
`depends_on`; it's for dependencies Terraform can't see in the expressions (an IAM policy
that must exist before an app uses it, for instance).

Resources with no path between them are handled in parallel (10 at a time by default,
`-parallelism=n`). That is why the order of blocks in your files doesn't matter at all.

### State: Terraform's memory

**State** (`terraform.tfstate`, a JSON document) maps each resource address to the real
object it manages: its ID in the provider (`i-0abc...`, a bucket name, a file path) and the
last known value of every attribute. Terraform needs it because:

- Most APIs can't answer "which of these objects did *this* configuration create?" State is
  that mapping.
- Plans compare three things: the **configuration** (what you want), the **state** (what
  Terraform last recorded) and the **real objects** (what a refresh finds now).
- It stores attributes known only after creation (generated IDs, IP addresses, random
  values) so other resources can reference them.

Consequences:

- **State is shared, so it lives in a remote backend.** S3, GCS, Azure Storage or Terraform
  Cloud, never a laptop or git. Two people with two copies of state will each create the
  same resources.
- **State needs locking.** A run takes a lock so two applies can't interleave. The GCS
  backend locks natively. The S3 backend locks with a lock file in the bucket
  (`use_lockfile = true`, Terraform 1.10 and later) or, in older setups, a DynamoDB table.
  A crashed run can leave a stale lock; `terraform force-unlock <id>` clears it, after you
  have checked that nobody is really running.
- **State contains secrets.** See the section below.

### plan, apply and refresh

`terraform plan` does this, in order:

1. Load configuration and state.
2. **Refresh**: ask each provider to read the current real object for every resource in
   state, and update an in-memory copy of state. (Not saved during plan.)
3. Compare the configuration with the refreshed state and decide an action per address:

| Symbol | Action | When |
|---|---|---|
| `+` | create | in config, not in state |
| `-` | destroy | in state, not in config |
| `~` | update in place | an argument changed and the provider can change it live |
| `-/+` | replace (destroy, then create) | an argument changed that the provider can't change live ("forces replacement") |
| `+/-` | replace, create first | the same, with `lifecycle { create_before_destroy = true }` |
| `<=` | read | a data source deferred to apply |

`terraform apply` makes a plan (or takes a saved one: `plan -out=tfplan` then
`apply tfplan`), then walks the graph and calls the providers, writing state as each
resource finishes. If an apply fails halfway, state reflects what was done; the next plan
picks up from there.

**Drift** is a difference between state and reality caused outside Terraform (someone
edits a security group in the console). Refresh discovers it; the plan then proposes to put
things back to the configuration. To only *accept* reality into state without changing
anything, use `terraform apply -refresh-only` (the old `terraform refresh` command does
the same without asking, which is why it was deprecated).

### count, for_each and addresses

Both repeat a resource. They differ in how instances are **keyed**:

- `count = 3` gives `x[0]`, `x[1]`, `x[2]`. The key is a **position**.
- `for_each = toset(["api", "web"])` gives `x["api"]`, `x["web"]`. The key is a **name**.

Remove `"api"` from a `count` list of `["api", "web", "worker"]`, and `web` moves from index
1 to 0 and `worker` from 2 to 1. Terraform sees `x[0]` change its arguments (likely a
replace), `x[1]` likewise, and `x[2]` deleted. One removal, three resources disturbed. With
`for_each`, only `x["api"]` is destroyed. Use `count` for "zero or one" (`count = var.enabled ?
1 : 0`) and for truly identical copies; use `for_each` for anything with an identity.

Switching an existing resource from one to the other changes every address. Without help,
Terraform plans to destroy all the `x[0]` style instances and create all the `x["api"]`
style ones.

### moved, import and removed: refactoring without destroying

These blocks change what Terraform believes about addresses, in configuration, so the change
is reviewed in a PR and applies the same way in every environment:

```hcl
moved {
  from = aws_s3_bucket.logs
  to   = aws_s3_bucket.audit_logs
}

import {
  to = aws_s3_bucket.legacy
  id = "legacy-bucket-name"
}

removed {
  from = aws_s3_bucket.old
  lifecycle {
    destroy = false   # forget it, don't delete it
  }
}
```

- **`moved`** says "the object at this old address now lives at this new one". The plan
  shows `has moved to` instead of destroy and create. It works for renames, for moving into
  or out of modules and for `count` to `for_each` (`from = x[0]`, `to = x["api"]`).
- **`import`** (Terraform 1.5 and later) adopts an object that already exists. `terraform
  plan -generate-config-out=generated.tf` can write a starting resource block for it.
- **`removed`** (Terraform 1.7 and later) drops a resource from state without destroying the
  real object.

The `terraform state mv`, `terraform import` and `terraform state rm` commands do the same
things directly to state. They work, but they leave no record in the code and they have to
be repeated by hand for each environment, so prefer the blocks.

A `moved` block can stay in the code for as long as any environment might still have state
at the old address. Removing it too early brings the destroy-and-create back for whoever
hasn't applied yet.

### `terraform_data`

`terraform_data` is a built-in resource (no provider needed) that just stores a value in
state. It is useful for triggering replacement of other resources when some value changes
(`replace_triggered_by`), and for running provisioners. It is also a handy stand-in when you
want to learn how plans behave without touching a cloud.

## Secrets and Terraform

This is the part most teams get wrong, so take it slowly.

**1. Secrets end up in state, in plain text.** Any value a resource or data source handles is
stored in state: a generated `random_password`, a database password you pass in, a private
key from `tls_private_key`, a secret read with a data source like
`aws_secretsmanager_secret_version`. State is JSON on disk or in a bucket. There is no
encryption inside it.

**2. The plan file contains them too.** A saved plan (`-out=tfplan`) holds the values it
would write. CI systems that store plans as build artifacts are storing secrets.

**3. `sensitive` only hides display.** Marking a variable or output `sensitive = true` makes
Terraform print `(sensitive value)` in plan and apply output, so secrets stay out of CI
logs. It does nothing to state. And `terraform output <name>`, `-raw` and `-json` still
print sensitive values in clear text, by design. `nonsensitive()` removes even the display protection.

**4. So protect the backend as if it were the secret store.**

- Encrypt it at rest (S3 server-side encryption with a KMS key you control; GCS with a
  customer-managed key if your policy requires it).
- Limit who can read it. Read access to the state bucket is read access to every secret in
  it. Usually that means CI's identity and a small break-glass group, not every developer.
- Turn on versioning (to recover from a bad write) and access logging (to know who read it).
- Split state per environment and per team, so one leak exposes less.

**5. Keep secrets out of state where you can.**

- **Prefer runtime fetching.** Let the workload read the secret from a secret manager (AWS
  Secrets Manager, GCP Secret Manager, Vault) when it starts, with its own identity (see
  f09). Terraform creates the secret *container* and the access policy, not the value.
- **Ephemeral values** (Terraform 1.10 and later). An `ephemeral` resource, variable or
  output exists only during a single run and is never written to plan or state. For
  example, an ephemeral resource can fetch a secret to configure a provider.
- **Write-only arguments** (Terraform 1.11 and later). Some resource arguments, usually named
  with a `_wo` suffix (for example a database `password_wo`, with a `password_wo_version`
  you bump to rotate), are sent to the provider but never stored. They accept ephemeral
  values. Check your provider's documentation for which resources support them.
- If a generated secret must exist in Terraform (a `random_password` feeding a database),
  accept that it lives in state, and protect the backend as above.

## Try it

Everything here uses local providers only. Work in an empty directory.

**1. A small configuration.** Create `main.tf`:

```hcl
terraform {
  required_providers {
    random = {
      source = "hashicorp/random"
    }
    local = {
      source = "hashicorp/local"
    }
  }
}

variable "names" {
  type    = list(string)
  default = ["red", "green", "blue"]
}

resource "random_pet" "p" {
  count  = length(var.names)
  prefix = var.names[count.index]
}

resource "local_file" "f" {
  filename = "${path.module}/pets.txt"
  content  = join("\n", random_pet.p[*].id)
}

resource "random_password" "pw" {
  length = 16
}

output "pw" {
  value     = random_password.pw.result
  sensitive = true
}
```

```bash
terraform init
terraform plan
terraform apply -auto-approve
terraform graph | grep -- '->'
```

The graph lines show `local_file.f` depending on `random_pet.p`.

**2. See the secret in state.**

```bash
terraform output
terraform output -raw pw; echo
jq -r '.resources[] | select(.type == "random_password") | .instances[0].attributes.result' terraform.tfstate
```

The first command shows `pw = <sensitive>`. The other two print the password in clear text:
asking for a sensitive output by name is allowed, and the state file is plain JSON.

**3. The count trap.** Remove `"red"` from the default list and plan:

```bash
terraform plan -var='names=["green","blue"]'
```

Expect `random_pet.p[0]` and `random_pet.p[1]` to be replaced (their prefix changed),
`random_pet.p[2]` destroyed "because index [2] is out of range for count", and the file
replaced because its content changes: four resources disturbed for one removal.

**4. Switch to for_each, then fix the addresses.** Change the resource to:

```hcl
resource "random_pet" "p" {
  for_each = toset(var.names)
  prefix   = each.key
}
```

and the file content to `join("\n", [for p in random_pet.p : p.id])`. Plan: everything is
destroyed and created. Now add, for each name, a block like:

```hcl
moved {
  from = random_pet.p[0]
  to   = random_pet.p["red"]
}
```

Plan again. Expect `random_pet.p[0] has moved to random_pet.p["red"]` (and the same for the
others) and no pet destroyed. `local_file.f` is still replaced, and that one is real:
iterating over a `for_each` resource walks its keys in sorted order (blue, green, red), not
list order, so the file's content changed. Read every line of the plan, not just the ones
you expected.

**5. Drift.** Apply first (`terraform apply -auto-approve`), then edit `pets.txt` by hand
and run `terraform plan`. During refresh the `local_file` provider sees the file no longer
matches what it wrote, treats the resource as gone, and the plan shows
`local_file.f will be created`. Run
`terraform apply -auto-approve` to put it back.

## Common mistakes

- **Approving a plan you didn't read to the end.** Look for `must be replaced`,
  `forces replacement` and the summary line `Plan: X to add, Y to change, Z to destroy`.
  Any destroy you didn't expect is a stop.
- **`count` over a list of named things.** Inserting or removing in the middle reshuffles
  every later index.
- **Refactoring addresses without `moved`.** Renaming a resource or wrapping it in a module
  looks like a no-op in code review and is a destroy-and-create in the plan.
- **Believing `sensitive = true` protects the secret.** It protects logs, not state.
- **State in git or on a laptop.** Secrets leak, and two copies diverge.
- **Stale locks.** `Error acquiring the state lock` after a killed CI job. Confirm nothing is
  running before `force-unlock`.
- **`terraform refresh` to "fix" a plan.** It silently writes whatever it finds into state,
  including the effects of a mistake. Use `apply -refresh-only` and read what it proposes.

## AWS ↔ GCP

| Concern | AWS | GCP |
|---|---|---|
| Remote state backend | `s3` backend | `gcs` backend |
| Locking | `use_lockfile = true` (lock object in the bucket); older: DynamoDB table | built into the `gcs` backend |
| Encryption at rest | SSE-S3 or SSE-KMS (`kms_key_id`) | Google-managed by default; customer-managed key (`kms_encryption_key`) |
| Who can read state | bucket policy plus IAM on the bucket and KMS key | IAM on the bucket (and the key, if CMEK) |
| Runtime secret store | Secrets Manager, SSM Parameter Store | Secret Manager |

## Check yourself

1. What three things does `terraform plan` compare, and where does each come from?
2. You rename `aws_iam_role.app` to `aws_iam_role.service`. What will plan show, and what do
   you add so it shows nothing destructive?
3. Why is `for_each` usually safer than `count` for a list of environments?
4. A colleague says "the database password is safe, we marked the variable sensitive". What do
   you tell them?
5. What is drift, how does Terraform find it, and what are your two options when it does?
6. When would you use a `removed` block instead of deleting the resource block?

<details>
<summary>Answers</summary>

1. The configuration (your `.tf` files), the state (from the backend) and the real objects
   (read by the providers during refresh). The plan is the set of actions that makes reality
   match the configuration, given what state says Terraform manages.
2. A destroy of `aws_iam_role.app` and a create of `aws_iam_role.service`, because the address
   is the identity. Add `moved { from = aws_iam_role.app  to = aws_iam_role.service }`.
3. `for_each` keys instances by name, so adding or removing one environment affects only
   that instance. With `count`, removing an element shifts every later index and causes
   replacements of unrelated instances.
4. `sensitive` only keeps it out of CLI output. The value is still stored in plain text in
   state and in any saved plan, and `terraform output -raw` prints it. Protect the backend
   (encryption, tight read access), and better, fetch the secret at runtime or use
   ephemeral values and write-only arguments so it never reaches state.
5. A change made to a real object outside Terraform. Refresh, at the start of plan, reads
   the real object and sees it differs from state. Either let the plan revert it to match the
   configuration, or accept it by updating the configuration (and `apply -refresh-only` to
   record it).
6. When the real object must keep existing (it's being handed to another configuration or
   team, or it's being managed by hand from now on) and you only want Terraform to stop
   managing it.

</details>

## Further reading

- *Terraform: Up & Running*, 3rd ed. (Brikman): ch. 3 "How to Manage Terraform State",
  ch. 5 "Terraform Tips and Tricks: Loops, If-Statements, Deployment, and Gotchas", ch. 6
  "Managing Secrets with Terraform".
- State: <https://developer.hashicorp.com/terraform/language/state>
- Sensitive data in state:
  <https://developer.hashicorp.com/terraform/language/state/sensitive-data>
- Refactoring with `moved`: <https://developer.hashicorp.com/terraform/language/modules/develop/refactoring>
- `import` blocks: <https://developer.hashicorp.com/terraform/language/import>
- Ephemeral values and write-only arguments:
  <https://developer.hashicorp.com/terraform/language/manage-sensitive-data>
- `terraform_data`: <https://developer.hashicorp.com/terraform/language/resources/terraform-data>
