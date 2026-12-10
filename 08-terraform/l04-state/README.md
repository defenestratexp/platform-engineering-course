# l04 State: backends, locking, imports and surgery

By the end you can read a state file and explain every top-level field, choose and configure
a remote backend with locking and encryption, decide how to divide an estate into states,
share values between states safely, adopt existing infrastructure with `import` blocks,
and move resources between addresses and between states without destroying anything.

## Why it matters on a platform team

State is the most valuable and most dangerous file a platform team owns. It is the only
record of which real objects each configuration manages; it holds every secret those
objects touched; and every plan and apply of a stack goes through it. On a large estate the
questions are no longer "local or remote?" but "how many states, split along which lines,
who can read each, and how do we move things between them when teams and architecture
change?" Splitting, merging and adopting resources is routine work, and doing it without a
single accidental destroy is the skill.

[f08](../../00-fundamentals/f08-terraform-mental-model/) covered what state is, why it
must be remote and locked, and where secrets end up. This lesson is the operational side.

## Concepts

### What's in a state file

```bash
terraform state pull | jq '{version, terraform_version, serial, lineage}'
```

| Field | Meaning |
|---|---|
| `version` | format version of the state file itself (currently 4) |
| `terraform_version` | the Terraform version that last wrote it |
| `serial` | increases by one on every write |
| `lineage` | a UUID set when the state was first created, never changed |
| `outputs` | the root module's outputs (child module outputs aren't stored) |
| `resources[]` | one entry per resource block: `mode` (`managed` or `data`), `type`, `name`, `module`, `provider`, and `instances[]` with each instance's `index_key`, `attributes`, `dependencies` and `schema_version` |
| `check_results` | the last results of `check` blocks and conditions |

`lineage` and `serial` protect you. `terraform state push` refuses a state with a different
lineage (it's another project's state) or a lower serial (it's older than what's stored),
unless you add `-force`, which turns both checks off. When you restore a backup, the serial
tells you which copy is newest, and the lineage tells you it belongs to this project.

`terraform state list` lists addresses; `terraform state show ADDR` shows one instance's
attributes; `terraform show -json` gives the whole state as documented JSON (the format
`verify.sh` scripts read).

### Remote backends

A **backend** decides where state is stored and how it's locked. Backends are built into
Terraform (they aren't plugins), and only the root module can declare one.

```hcl
terraform {
  backend "gcs" {
    bucket = "example-tfstate-prod"
    prefix = "network/europe-west1"
  }
}
```

```hcl
terraform {
  backend "s3" {
    bucket       = "example-tfstate-prod"
    key          = "network/eu-west-1/terraform.tfstate"
    region       = "eu-west-1"
    use_lockfile = true
    encrypt      = true
  }
}
```

**Locking.** A lock stops two runs from writing the same state at once.

- **GCS** locks natively: a lock object (`<prefix>/default.tflock`) is created with a
  conditional write, so only one run can hold it.
- **S3** locks with a lock object next to the state when `use_lockfile = true`
  (Terraform 1.10 and later). Older configurations use a DynamoDB table
  (`dynamodb_table = "..."`); that method is deprecated from 1.11, so plan to move off it.
- A run that dies can leave a lock behind. Every later run fails with `Error acquiring the
  state lock` and prints the lock's ID, who took it, and when. Find out whether that run
  is really gone (CI job history, the person named), then
  `terraform force-unlock LOCK_ID`. Never unlock a run that might still be writing.

**Partial configuration.** Keep environment-specific settings out of the code and pass them
at init, so one configuration serves many environments:

```hcl
terraform {
  backend "gcs" {}
}
```

```bash
terraform init -backend-config=backends/prod-europe-west1.gcs.tfbackend
# or: terraform init -backend-config="bucket=example-tfstate-prod" -backend-config="prefix=network/europe-west1"
```

The resolved settings are cached in `.terraform/`, so keep that directory out of artifacts.
Credentials come from the environment (Application Default Credentials or workload identity
federation on GCP, the standard credential chain on AWS), never from the backend block.

**Changing backend.** Edit the block and run `terraform init -migrate-state`; Terraform
copies the current state to the new backend. Only the latest version is copied, so archive
the old location's history yourself. `-reconfigure` starts fresh without migrating.

### Securing the backend

Everything in state is in clear text: every attribute, every generated password, every
sensitive output. Treat the bucket as a secret store:

- **Access:** only the identities that run plans and applies (CI service accounts) can read
  and write. Humans get read access through a break-glass process, not by default. Anyone
  who can read the bucket can read every secret in it.
- **Encryption at rest:** on by default in both clouds. Add a customer-managed key
  (`kms_encryption_key` on the `gcs` backend; `kms_key_id` on `s3`) where policy needs it;
  then access to the key is also access to the state.
- **Versioning:** turn on object versioning so a bad write or a deleted state can be
  rolled back. Test the restore.
- **Audit:** data-access logging on the bucket records who read state.
- **One bucket or many:** separate buckets (or at least separate prefixes with separate IAM)
  per environment, so a dev pipeline can't read production state.

### How many states? Blast radius

Every resource in one state shares a lock, a refresh and a permission boundary. Split state
so that:

- **A mistake is contained.** A bad apply can only touch what that state manages.
- **Plans stay fast.** Refresh reads every resource; thousands of resources mean slow plans
  and `-target` habits.
- **Ownership is clear.** The network team's state, the platform team's cluster state, each
  service team's state (Conway's law in practice).
- **Things that change at different rates are apart.** The VPC changes yearly, the
  deployment daily.

A common layout for a multi-region GCP estate: one state per **layer** (organisation and
projects, network, clusters, shared services, each application), per **environment**, per
**region** where resources are regional:

```
live/
  prod/
    network/              gcs prefix prod/network          (global VPC, all subnets)
    gke/europe-west1/     gcs prefix prod/gke/europe-west1
    gke/us-central1/      gcs prefix prod/gke/us-central1
    apps/payments/        gcs prefix prod/apps/payments
  staging/
    ...
```

The same module code is called from each directory with different inputs.

### Workspaces versus separate directories

**CLI workspaces** give one configuration several states (`terraform workspace new
staging`; the GCS backend stores each as `<prefix>/<workspace>.tfstate`). The configuration
can read `terraform.workspace`. They work for short-lived copies of one stack (a feature
environment). They're a poor fit for long-lived environments: every environment shares one
backend configuration and therefore one set of credentials and one bucket, the code becomes
`terraform.workspace == "prod" ? ... : ...`, and nothing in the directory tells you which
workspace you're about to apply to. Separate directories (or separate backend config files)
per environment make the difference visible and let production have its own bucket and
permissions.

(HCP Terraform also has "workspaces", which are separate environments with their own
state, variables and permissions; same word, different thing.)

### Sharing values between states

The app stack needs the network's subnet. Options, best first:

1. **A data source that looks the thing up** (`data "google_compute_subnetwork"` by name
   and region, `data "aws_subnet"` by tags). Self-contained, needs only read access to the
   resource, and always current.
2. **An input variable**, filled by the pipeline or a `tfvars` file. Simple, explicit, but
   someone must keep it up to date.
3. **`data "terraform_remote_state"`**, reading the other stack's root outputs:

   ```hcl
   data "terraform_remote_state" "network" {
     backend = "gcs"
     config = {
       bucket = "example-tfstate-prod"
       prefix = "prod/network"
     }
   }

   locals {
     subnet = data.terraform_remote_state.network.outputs.subnet_self_links["europe-west1"]
   }
   ```

   Convenient, but reading outputs requires read access to the **whole** state, secrets
   included, and it couples the two stacks' output names. If you use it, keep it in the
   root module (pass values into child modules as variables), and use `defaults` so the
   consumer can still plan before the producer exists.

### Changing what state says: in code first

Ways to change state, from best to worst:

1. **Configuration blocks**, reviewed in a PR and applied by the normal pipeline:
   - `moved { from = ..., to = ... }`: a new address for the same object (l02).
   - `removed { from = ...; lifecycle { destroy = false } }` (1.7+): stop managing it,
     leave it running. The plan says `will no longer be managed by Terraform, but will not
     be destroyed`, and the JSON action is `forget`.
   - `import { to = ..., id = ... }` (1.5+): adopt an object that already exists.
2. **State commands**, run by hand: `terraform state mv`, `terraform state rm`,
   `terraform import`, `terraform state replace-provider`. They work immediately with no plan
   and leave no record in the code. Fine for one-off surgery on one state; wrong for
   anything that must happen in every environment.
3. **Editing the JSON** (`state pull` → edit → `state push`): last resort, with a backup,
   a diff and a serial bump.

Always take a backup first: `terraform state pull > backup-$(date +%s).tfstate`.

### import blocks

```hcl
import {
  to = google_storage_bucket.legacy
  id = "example-legacy-assets"
}

resource "google_storage_bucket" "legacy" {
  name     = "example-legacy-assets"
  location = "EU"
}
```

- The plan shows `will be imported`, plus any changes needed to make the object match the
  configuration. Write the configuration until the plan shows **only** the import: anything
  else (`# forces replacement` in particular) would change the real object on apply.
- **`terraform plan -generate-config-out=generated.tf`** writes a starting resource block
  for each import block that has none. Review it: it includes every attribute, often
  including ones you should leave to defaults.
- The `id` format is decided by the provider and documented at the bottom of each resource's
  page ("Import"). It's often not what you'd guess: a GCP resource may take
  `projects/{project}/global/networks/{name}`, `random_id` takes the bytes as base64url.
- Not every resource can be imported. If the provider hasn't implemented it, the plan fails
  with `Resource Import Not Implemented` (`local_file` is an example). Some imports recover
  only the ID: recent Terraform versions can import `terraform_data`, but its `input` comes
  back empty, so the first apply after the import updates it.
- `id` can be an expression (1.6+) and `import` accepts `for_each` (1.7+), so one block can
  adopt a map of objects.
- Once applied, an import block is a no-op. Remove it after every environment has applied
  it; a leftover block fails in a new environment where that ID doesn't exist.

### Moving resources between states

There's no block that moves a resource from one state to another. The usual recipes:

- **`terraform state mv` with two files.** For local state files (or after pulling remote
  states to files):

  ```bash
  terraform state mv -state=monolith.tfstate -state-out=network.tfstate \
      'google_compute_subnetwork.app["europe-west1"]' 'google_compute_subnetwork.app["europe-west1"]'
  ```

  Then push the files back to their backends. `-state` and `-state-out` are legacy flags
  that work only with local state files.
- **Remove and import.** In the old stack, a `removed` block with `destroy = false`; in the
  new stack, the resource block plus an `import` block. Fully reviewable, works across any
  backends, but only for resources that support import.
- **Copy and forget.** Copy the whole state to the new stack, then each stack forgets what
  it doesn't own with `removed` blocks. Works for anything, including resources that can't
  be imported, but both copies share one `lineage`, and between the copy and the forget
  every resource is in two states: freeze both pipelines while you do it.

Whatever the recipe, the end check is the same: **both stacks plan `No changes`**, and the
old stack's state and configuration no longer contain the moved resources. A resource
left in two states is destroyed by whichever stack drops it first.

### Recovering from accidents

| Situation | What happened | Recovery |
|---|---|---|
| `Error acquiring the state lock` | a run is in progress, or died holding the lock | confirm nothing runs, then `terraform force-unlock ID` |
| apply failed halfway | state has what finished; the next plan continues | read the error, fix, plan again |
| apply created things but the state write failed | orphans: real objects not in state | import them, or delete them by hand |
| state overwritten or corrupted | a bad push or a bug | restore the previous object version from the bucket |
| resource deleted from code by mistake | the plan proposes a destroy | put it back, or `removed` with `destroy = false` |
| drift | someone changed a resource outside Terraform | fix the cause; either revert with a normal apply, or update the code and accept with `apply -refresh-only` |

## Try it

Local state only; the `random` provider. Work in an empty directory.

**1. Import, with generated configuration.** Create `main.tf`:

```hcl
terraform {
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

import {
  to = random_id.legacy
  id = "wP_uQg"
}
```

```bash
terraform init
terraform plan -generate-config-out=generated.tf
cat generated.tf
terraform apply -auto-approve
terraform state show random_id.legacy | grep hex
```

Expect `1 to import, 0 to add`, a warning that config generation is experimental, a
generated `random_id` block, and `hex = "c0ffee42"`: `wP_uQg` is those four bytes in
base64url.

**2. Read the state's identity.**

```bash
terraform state pull | jq '{version, serial, lineage, terraform_version}'
```

Apply again after any change and watch `serial` grow while `lineage` stays.

**3. Move a resource to another state file.** Add `resource "random_pet" "a" {}` and
`resource "random_pet" "b" {}`, apply, then:

```bash
terraform state mv -state=terraform.tfstate -state-out=other.tfstate random_pet.b random_pet.b
jq '.resources | length' other.tfstate
terraform plan
```

Expect `1` resource in `other.tfstate`, and a plan that wants to **create** `random_pet.b`
here, because the configuration still has it and this state no longer does. Moving state
without moving configuration is half a job.

**4. Forget without destroying.** Delete both `random_pet` blocks and add:

```hcl
removed {
  from = random_pet.a
  lifecycle {
    destroy = false
  }
}
```

```bash
terraform plan
```

Expect `random_pet.a will no longer be managed by Terraform, but will not be destroyed`
and `0 to destroy`. Without the block, the plan would destroy it.

## Common mistakes

- **No locking**, or `-lock=false` on applies. Two runs interleave and corrupt state.
- **`force-unlock` on a lock that a live run holds.** Both runs then write.
- **Wide read access to the state bucket.** It's read access to every secret in it.
- **One giant state.** Slow plans, shared blast radius, everyone needs write access.
- **Workspaces for prod versus dev.** One bucket and credentials for both, and a
  `terraform workspace select` away from applying to the wrong one.
- **`terraform_remote_state` everywhere.** Every consumer can read the producer's secrets,
  and output renames break consumers.
- **`state rm` without changing the code.** The next plan creates the resource again (and
  fails with "already exists", or makes a duplicate).
- **Deleting a resource block to "stop managing" it.** That's a destroy. Use `removed`.
- **Import with configuration that doesn't match.** The plan shows `will be imported` and
  `must be replaced`; applying it destroys what you meant to adopt.
- **Leaving `import` blocks in shared code.** They fail in an environment where the ID
  doesn't exist.

## AWS ↔ GCP

| Concern | AWS | GCP |
|---|---|---|
| Backend | `s3` | `gcs` |
| Lock | `use_lockfile = true` (1.10+); legacy DynamoDB table | built in (`.tflock` object) |
| Encryption | SSE-S3 default; `kms_key_id` for SSE-KMS | Google-managed default; `kms_encryption_key` for CMEK |
| Versioning / recovery | S3 versioning, MFA delete | object versioning, soft delete, retention policy |
| Access control | bucket policy + IAM, KMS key policy | IAM on the bucket (uniform bucket-level access), IAM on the key |
| Audit | CloudTrail data events | Cloud Audit Logs data access logs |
| Lookups instead of remote state | `data "aws_vpc"`, `data "aws_subnet"` by tags | `data "google_compute_network"`, `data "google_compute_subnetwork"` by name |

## Check yourself

1. Two backups of a state have the same lineage; one has serial 41, the other 57. Which do
   you restore, and what does it mean if the lineages differ?
2. CI fails with `Error acquiring the state lock`. What do you check before running
   `force-unlock`?
3. Why are separate directories (and backend configs) usually better than CLI workspaces for
   production versus staging?
4. Give two reasons to prefer a data source over `terraform_remote_state`.
5. You `import` a bucket, and the plan shows `will be imported` and `must be replaced`. What
   do you do?
6. You need to move `local_file.x` (which can't be imported) from stack A to stack B
   without recreating it. Outline two ways.

<details>
<summary>Answers</summary>

1. Serial 57: it's the newer write of the same project. Different lineages mean the files
   belong to different projects (or one was recreated from scratch), and `state push`
   refuses it without `-force`.
2. The lock info (who, which operation, when) and whether that run is still going: the CI
   job's status, or ask the person named. Only unlock when you're sure nothing holds it, or
   two writers will interleave.
3. Each environment gets its own backend config, bucket and permissions, so a staging
   pipeline can't touch production state; the directory you're in says which environment
   you're changing; and the code doesn't fill with `terraform.workspace` conditionals.
4. It needs read access only to the resource, not to another stack's entire state with
   its secrets; it's always current, even if the other stack hasn't applied; and it doesn't
   couple you to another stack's output names.
5. Don't apply. Find the `# forces replacement` argument and change the configuration
   to match the real object, until the plan shows only the import.
6. `terraform state mv -state=A.tfstate -state-out=B.tfstate x x` on pulled copies, then
   push both and move the resource block from A's code to B's. Or copy A's whole state to
   B and use `removed { destroy = false }` blocks so each stack forgets what it doesn't own.
   Either way, finish with both stacks planning `No changes`.

</details>

## Practice more

- [drills/c5-terraform-already-exists](../drills/c5-terraform-already-exists/): apply
  fails, the resource already exists.
- [drills/c6-terraform-state-locked](../drills/c6-terraform-state-locked/): every pipeline
  run fails to get the state lock.
- [drills/c8-terraform-secret-in-logs](../drills/c8-terraform-secret-in-logs/): the
  database password is in the build log.

## Further reading

- *Terraform in Depth* (Hafner): ch. 6 "State Management".
- State: <https://developer.hashicorp.com/terraform/language/state>
- Backend configuration: <https://developer.hashicorp.com/terraform/language/backend>
- `gcs` backend: <https://developer.hashicorp.com/terraform/language/backend/gcs>
- `s3` backend (including `use_lockfile`):
  <https://developer.hashicorp.com/terraform/language/backend/s3>
- Workspaces: <https://developer.hashicorp.com/terraform/language/state/workspaces>
- `terraform_remote_state`:
  <https://developer.hashicorp.com/terraform/language/state/remote-state-data>
- `import` blocks and config generation:
  <https://developer.hashicorp.com/terraform/language/import> and
  <https://developer.hashicorp.com/terraform/language/import/generating-configuration>
- `removed` blocks: <https://developer.hashicorp.com/terraform/language/resources/syntax#removing-resources>
- State commands: <https://developer.hashicorp.com/terraform/cli/commands/state>
- `force-unlock`: <https://developer.hashicorp.com/terraform/cli/commands/force-unlock>
- `random_id` import format:
  <https://registry.terraform.io/providers/hashicorp/random/latest/docs/resources/id>
