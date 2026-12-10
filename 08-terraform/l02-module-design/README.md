# l02 Module design that scales

By the end you can design a module's interface the way you would design a function's
signature, choose between composing small modules and nesting them, pin and release modules
with semantic versions, pass providers into modules for multi-region work, and refactor
copy-pasted resources into a module called with `for_each` without recreating anything.

## Why it matters on a platform team

A platform team's Terraform is mostly modules: a network module, a cluster module, a
service-identity module, consumed by dozens or hundreds of root configurations, one per
environment and region. A module's inputs and outputs are an API that other teams build
on. Get the interface wrong and every change becomes a coordinated migration across every
caller. Get it right and you can change the internals, release a new version, and let
callers upgrade on their own schedule.

## Concepts

### What a module is

A **module** is a directory of `.tf` files. That's all. Every configuration is a module:
the directory you run `terraform` in is the **root module**, and any module it calls with a
`module` block is a **child module**. A module is plain HCL that combines what providers
already offer. Unlike a provider, it can't add new resource types or talk to an API itself.

```hcl
module "network" {
  source = "./modules/network"     # where the code is
  # version = "~> 3.1"             # only for registry sources

  name        = "core"             # everything else is the module's input variables
  region_cidr = { "europe-west1" = "10.0.0.0/16", "us-central1" = "10.1.0.0/16" }
}

resource "google_container_cluster" "eu" {
  network    = module.network.network_self_link            # outputs are read like attributes
  subnetwork = module.network.subnet_self_links["europe-west1"]
  # ...
}
```

Think of it as a function:

| Function | Module |
|---|---|
| parameters | `variable` blocks (`var.x` inside) |
| return values | `output` blocks (`module.<name>.<output>` outside) |
| local variables | `locals` (invisible from outside) |
| the body | resources, data sources, nested module calls |

The caller can set inputs and read outputs and nothing else. It can't reach in and
reference `module.network.google_compute_network.main`. That boundary is what lets the
module's author change the internals safely.

`terraform init` installs modules too: local paths are used in place, remote sources are
downloaded into `.terraform/modules/`. Add or change a `source` or `version` and you must
run `init` again.

### The interface is the product

Design the inputs and outputs first, from the caller's point of view.

**Inputs.**

- **Ask for intent, not implementation.** `tier = "critical"` is better than six booleans
  that together mean "critical". The module maps intent to settings, and can change that
  mapping later without breaking callers.
- **Type everything precisely**, and **describe everything**. `description` is the
  documentation: registries and tools like `terraform-docs` render it.
- **Required inputs are things only the caller knows** (name, region, CIDR). Everything else
  gets a **sensible default** that's right for most callers and safe for all of them
  (private by default, deletion protection on, the platform's standard labels).
- **Group related optional settings in an object with `optional()` attributes**, rather
  than twenty top-level variables:

  ```hcl
  variable "autoscaling" {
    description = "Node pool autoscaling. Omit to use the platform defaults."
    type = object({
      min_nodes = optional(number, 1)
      max_nodes = optional(number, 5)
      location_policy = optional(string, "BALANCED")
    })
    default  = {}
    nullable = false
  }
  ```

  A caller who passes `{ max_nodes = 20 }` gets the other two defaults filled in.
- **Validate at the boundary.** A `validation` block that says "`max_nodes` must be at
  least `min_nodes`" turns a confusing API error ten minutes into an apply into a clear
  message at plan time. (Cross-attribute checks inside one object work in any version;
  checks across separate variables need Terraform 1.9+.)
- **Prefer maps keyed by name to lists** for anything the module will `for_each` over, so
  callers get stable addresses.

**Outputs.**

- Output **specific attributes** (`network_self_link`, `service_account_email`), not whole
  resource objects. A whole-resource output couples every caller to the provider's schema
  and can drag sensitive attributes along.
- Output what callers need to **extend** the module instead of adding inputs for every case.
  A cluster module that outputs its node service account's email lets callers grant that
  account whatever roles they need with their own `google_project_iam_member`; the module
  doesn't have to model every permission.
- Mark outputs derived from secrets `sensitive = true` (Terraform refuses to output a
  sensitive value from an output that isn't marked).

### Small modules, composed

Two ways to build something big:

- **Nesting**: the cluster module calls the network module, which calls the firewall module.
  The caller sees one module and one giant interface that has to pass every option down
  through every layer.
- **Composition**: the root module calls the network module and the cluster module side by
  side and wires an output of one into an input of the other.

```hcl
module "network" {
  source = "git::https://git.example.com/platform/terraform-modules.git//network?ref=v3.4.1"
  name   = "core"
  region_cidr = var.region_cidr
}

module "cluster" {
  source   = "git::https://git.example.com/platform/terraform-modules.git//gke-cluster?ref=v7.2.0"
  for_each = var.region_cidr

  name       = "core-${each.key}"
  region     = each.key
  network    = module.network.network_self_link
  subnetwork = module.network.subnet_self_links[each.key]
}
```

Prefer composition. Each module stays small, focused and testable on its own; callers
can swap one piece (bring their own network) without forking the other; and the data flow
is visible in one file. Keep nesting for genuinely private helpers that ship inside a
module (by convention in its `modules/` subdirectory), and keep it one level deep.

**What makes a good module boundary:** a set of resources that are created, changed and
destroyed together, owned by one team, with a small interface to the outside. "A GKE node
pool with its service account and IAM bindings" is a good module. "A wrapper around one
`google_storage_bucket` that renames its arguments" is not: it adds a layer without adding
any decisions, and every new provider argument needs a new module release.

### DRY, but readable

Modules remove repetition, and too much removal hurts too. Watch for:

- A module with a boolean for every caller's special case. Two callers that need different
  things may need two modules, or one module plus a resource in the caller.
- `for_each` over a deeply nested map, where nobody can tell from the root which resources
  exist. Sometimes three explicit module blocks are clearer than one generated from data.
- Indirection for its own sake: locals that only rename variables, modules that only call
  another module.

The test is the reader: someone new should be able to open the root module and say what
gets created, where, and why.

### No providers inside modules

A reusable module declares which providers it needs, and nothing more:

```hcl
# modules/network/versions.tf
terraform {
  required_version = ">= 1.9.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0, < 8.0"     # a range: the root picks the exact version
    }
  }
}
```

The `provider "google" { ... }` block that sets project, region and credentials belongs in
the **root module** only. A child module that configures its own provider:

- can't be used with `count`, `for_each` or `depends_on`
  (`Module is incompatible with count, for_each, and depends_on`);
- can't be removed cleanly, because destroying its resources needs the provider
  configuration that you just deleted with it;
- decides credentials and region for its callers, which is the caller's job.

Constrain provider versions in modules with **ranges** (`>= 6.0, < 8.0`) and pin exactly
in the root (through `.terraform.lock.hcl`). Exact pins in shared modules make it
impossible for a root to satisfy two modules at once.

### Passing providers: multi-region and multi-project

By default a child module **inherits** the caller's default (unaliased) provider
configurations. To hand it a different one, use `providers`:

```hcl
provider "google" {
  project = var.project
  region  = "europe-west1"
}

provider "google" {
  alias   = "dr"
  project = var.dr_project
  region  = "us-central1"
}

module "bucket_primary" {
  source = "./modules/state-bucket"
}

module "bucket_dr" {
  source    = "./modules/state-bucket"
  providers = { google = google.dr }
}
```

A module that needs **two** configurations of the same provider (replicate from primary to
DR, say) declares them with `configuration_aliases`, and the caller maps both:

```hcl
# in the module
terraform {
  required_providers {
    google = {
      source                = "hashicorp/google"
      configuration_aliases = [google.primary, google.dr]
    }
  }
}

# in the caller
module "replicated" {
  source    = "./modules/replicated-bucket"
  providers = { google.primary = google, google.dr = google.dr }
}
```

The `providers` map is static: you can't choose a provider per `for_each` instance. On GCP
that rarely matters, because almost every `google_*` resource takes `project` and `region`
(or `location`) as arguments, so one provider and a `for_each` over regions is enough. On
AWS the region traditionally came only from the provider, so multi-region meant one
provider alias and one module block per region; the AWS provider 6.0 and later also accepts
a `region` argument on most resources, which allows the GCP-style pattern.

### Module sources and versions

| Source | Example | How to pin |
|---|---|---|
| Local path | `./modules/network` | it moves with your repo; no version |
| Public or private registry | `terraform-google-modules/network/google` | `version = "~> 9.1"` |
| Git | `git::https://git.example.com/platform/tf-modules.git//network?ref=v3.4.1` | `?ref=` a tag (or a commit SHA) |
| Cloud storage | `gcs::https://www.googleapis.com/storage/v1/BUCKET/network-3.4.1.zip` | the object name |

- `//` separates the repository from a subdirectory inside it.
- `version` works **only** for registry sources. For Git, the `ref` is the version; leaving
  it off tracks the default branch, so every `init` may get different code.
- Local paths must start with `./` or `../`.

**Semantic versioning** is how a module promises compatibility:

- **MAJOR** (`3.x` → `4.0`): a breaking change: a required input added, an input or output
  removed or renamed, a type narrowed, or **a resource address changed without a `moved`
  block** (callers' resources would be destroyed).
- **MINOR** (`3.4` → `3.5`): new optional inputs, new outputs, new resources behind a flag
  that defaults to off.
- **PATCH** (`3.4.0` → `3.4.1`): fixes that change no interface and no plan for existing
  callers.

Version constraints:

| Constraint | Allows |
|---|---|
| `= 3.4.1` | exactly that |
| `~> 3.4` | `>= 3.4.0, < 4.0.0` (any 3.x from 3.4) |
| `~> 3.4.1` | `>= 3.4.1, < 3.5.0` (patches only) |
| `>= 3.4, < 5.0` | an explicit range |

Callers usually use `~> MAJOR.MINOR`. A module's changelog plus `moved` blocks for every
internal rename is what makes a minor upgrade safe across a hundred roots.

### for_each on modules

A `module` block takes `for_each` and `count` like a resource. Each instance gets its own
address prefix:

```
module.stack["payments"].random_id.suffix
module.stack["search"].random_id.suffix
```

`module.stack` is then a map of instances, so outputs are read per key
(`module.stack["payments"].service_name`) or collected with a `for` expression:
`{ for k, m in module.stack : k => m.service_name }`.

### Refactoring into a module without destroying anything

Moving a resource into a module changes its address, and an address is its identity in
state (see f08). Without help, the plan destroys the old address and creates the new one.
A `moved` block per resource tells Terraform it's the same object:

```hcl
moved {
  from = random_id.payments_suffix
  to   = module.stack["payments"].random_id.suffix
}
```

Things that commonly break a "pure" refactor:

- **`path.module` changes meaning.** Inside a module it's the module's own directory.
  A file path that was `./out/x.json` at the root becomes `./modules/stack/out/x.json`, and
  the plan replaces the file. Use `path.root` or pass the path in as an input.
- **Defaults that differ from what one copy had.** If one copy used a different value, the
  module needs an input for it, defaulting to the common value.
- **Map and label merges in a different order.** `merge` lets later arguments win; check
  that the merged result is identical, not just similar.
- **Moving the module's call** (`module.a` → `module.b`) needs only one `moved` block for
  the whole module: `from = module.a`, `to = module.b`.

A module author who renames something internal ships the `moved` block **inside the
module**, so every caller's next plan picks it up automatically.

### Repository layout for a module

```
terraform-google-network/      (or modules/network/ inside a monorepo)
  main.tf          resources
  variables.tf     inputs, with descriptions, types, validation
  outputs.tf       outputs, with descriptions
  versions.tf      required_version and required_providers (ranges)
  README.md        what it is, an example call, the inputs/outputs table
  examples/basic/  a root module that configures the provider and calls "../.."
  modules/         private submodules, if any
```

The `examples/` root doubles as the module's smoke test and, in l07, the place `terraform
test` runs from.

## Try it

Local providers only. Work in an empty directory.

**1. A module and two callers.** Create `modules/greeting/main.tf`:

```hcl
terraform {
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = ">= 3.6, < 4.0"
    }
  }
}

variable "name" {
  description = "Who to greet."
  type        = string
}

variable "words" {
  description = "Length of the random pet name."
  type        = number
  default     = 2
  validation {
    condition     = var.words >= 1 && var.words <= 4 && floor(var.words) == var.words
    error_message = "The words value must be a whole number from 1 to 4."
  }
}

resource "random_pet" "nick" {
  length = var.words
}

output "message" {
  description = "The greeting."
  value       = "hello ${var.name}, a.k.a. ${random_pet.nick.id}"
}
```

and a root `main.tf`:

```hcl
module "greet" {
  source   = "./modules/greeting"
  for_each = { ana = 2, bo = 3 }

  name  = each.key
  words = each.value
}

output "messages" {
  value = { for k, m in module.greet : k => m.message }
}
```

```bash
terraform init
terraform apply -auto-approve
terraform state list
```

Expect `module.greet["ana"].random_pet.nick` and `module.greet["bo"].random_pet.nick`.

**2. Validation at the boundary.** Change `bo = 3` to `bo = 7` and run `terraform plan`.
Expect `Invalid value for variable` with your message, before anything is planned. Put it
back.

**3. The interface hides internals.** Add `output "nick" { value =
module.greet["ana"].random_pet.nick.id }` to the root and plan. Expect
`Unsupported attribute ... This object does not have an attribute named "random_pet"`.
Remove it.

**4. Rename inside the module, safely.** Rename `random_pet.nick` to `random_pet.alias`
in the module (and its reference in the output) and plan: both pets are destroyed and
created. Add this to the module, plan again, and expect two `has moved to` lines and
`0 to add, 0 to change, 0 to destroy`:

```hcl
moved {
  from = random_pet.nick
  to   = random_pet.alias
}
```

Notice that the `moved` block lives in the module and uses addresses relative to it, so it
works for every caller and every instance.

**5. A provider block in a module.** Add `provider "random" {}` to the module and run
`terraform validate`. An *empty* block only earns `Warning: Redundant empty provider
block`: it's a leftover from older versions, where it declared "pass me this provider". A
block with any real setting in it (a project, a region, credentials) makes the module a
*legacy module*, and the `for_each` in the root then fails with `Module is incompatible
with count, for_each, and depends_on`. Remove it.

## Common mistakes

- **Provider blocks in child modules.** Breaks `for_each`, makes the module undeletable, and
  hides credentials and region decisions from the caller.
- **Exact provider pins in shared modules.** Two modules pinned to different exact versions
  can't be used in one root: `no available releases match the given constraints`.
- **Git sources without `?ref=`.** Every `init` may get a different module.
- **`version` on a Git or local source.** Version constraints only apply to registry
  modules; with `version` set, Terraform reads the source as a registry address and fails
  with `Invalid registry module source address`.
- **A breaking change in a minor release.** Removing an input, renaming an output or
  changing a resource address without a `moved` block breaks callers who use `~>`.
- **Outputting whole resources.** Callers come to depend on attributes you never meant to
  promise.
- **`path.module` for files the caller owns.** It points inside the module.
- **One module that does everything**, with a boolean per caller. Split it.

## AWS ↔ GCP

| Concern | AWS | GCP |
|---|---|---|
| Typical platform modules | VPC, EKS cluster, node group, IRSA role | VPC + subnets, GKE cluster, node pool, workload identity service account |
| Public module collections | `terraform-aws-modules/*` | `terraform-google-modules/*`, Cloud Foundation Fabric |
| Multi-region from one root | a provider alias per region (or `region` on resources with AWS provider 6.0+) | `region`/`location` on each resource; aliases mostly for separate projects |
| Multi-account / multi-project | provider alias with `assume_role` per account | provider alias with `project` (and `impersonate_service_account`) per project |
| Module storage | Git, private registry, `s3::` sources | Git, private registry, `gcs::` sources |
| Key-value metadata a module should merge | `tags` (and provider `default_tags`) | `labels` (and provider `default_labels`) |

## Check yourself

1. Why should a reusable module declare `required_providers` but no `provider` block?
2. A module output returns the whole `google_container_cluster` resource. What's the risk?
3. You rename a resource inside a module used by 80 root configurations. What do you ship
   with the change, and which version number do you bump?
4. What does `source = "git::https://git.example.com/m.git//vpc"` without `?ref=` mean in
   practice?
5. When would you write three module blocks instead of one with `for_each`?
6. Your module uses `path.module` in a `local_file` filename. A caller moves its existing
   root-level file resource into your module with a `moved` block, and the plan still shows
   a replacement. Why?

<details>
<summary>Answers</summary>

1. The root decides credentials, project and region, and may want to pass different
   configurations to different module instances. A module with its own provider block
   can't be used with `for_each`/`count`/`depends_on` and can't be cleanly removed.
   `required_providers` still says which provider (source and version range) the module
   needs.
2. Callers start depending on any of its attributes, so every provider schema change can
   break them, and sensitive attributes (like the cluster's CA or credentials) ride along.
   Output the specific attributes callers need.
3. A `moved` block inside the module from the old address to the new one, so every caller's
   next plan moves state instead of destroying. With the `moved` block it's a minor (or
   patch) release; without it, it's a breaking change and needs a major version.
4. Every `terraform init` fetches whatever is on the default branch at that moment, so two
   runs of the same code can use different module code. Pin a tag or commit.
5. When the instances differ enough that a data-driven `for_each` would hide what's created,
   or when they need different provider configurations (the `providers` map can't vary
   per instance).
6. Inside a module `path.module` is the module's directory, so the filename (which forces
   replacement when it changes) is different from the one in state. Use `path.root` or pass
   the directory in.

</details>

## Practice more

- [drills/c9-terraform-write-module](../drills/c9-terraform-write-module/): write the module
  everyone keeps copy-pasting.
- [drills/c3-terraform-refactor-destroys](../drills/c3-terraform-refactor-destroys/): the
  tidy-up that wants to delete production.

## Further reading

- *Terraform in Depth* (Hafner): ch. 3 "Terraform Variables and Modules".
- Modules overview: <https://developer.hashicorp.com/terraform/language/modules>
- Module blocks, `for_each` and `providers`:
  <https://developer.hashicorp.com/terraform/language/modules/syntax>
- Module sources: <https://developer.hashicorp.com/terraform/language/modules/sources>
- Providers within modules:
  <https://developer.hashicorp.com/terraform/language/modules/develop/providers>
- Module composition:
  <https://developer.hashicorp.com/terraform/language/modules/develop/composition>
- Refactoring with `moved`:
  <https://developer.hashicorp.com/terraform/language/modules/develop/refactoring>
- Version constraints: <https://developer.hashicorp.com/terraform/language/expressions/version-constraints>
- Standard module structure:
  <https://developer.hashicorp.com/terraform/language/modules/develop/structure>
- Semantic Versioning: <https://semver.org/>
