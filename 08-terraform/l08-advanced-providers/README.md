# l08 Providers in depth: aliases, multi-region composition, and what's underneath

By the end you can configure several copies of one provider (one per region or project),
hand the right one to each module instance, prove from the plan which configuration every
resource uses, explain how Terraform talks to a provider, and say where OpenTofu, CDKTF and
the newer language features (ephemeral values, write-only arguments, provider functions)
change the picture.

## Why it matters on a platform team

A multi-region estate is mostly the same stack stamped out in several regions, plus a few
global pieces (DNS zones, IAM, organization policy) that live in one place. Getting the
provider wiring wrong is quiet and expensive: a "europe-west1" stack that was really built
in `us-east1`, or global DNS records created in a regional project that gets deleted with
it. You also need to know the limits of the tool: some things people expect to write in one
loop can't be written that way in Terraform today.

## Concepts

### Provider configurations and aliases

A `provider` block is a **provider configuration**: the provider plugin plus the settings
it uses to talk to an API (project, region, credentials, endpoint). One configuration per
provider can be the **default** (no `alias`); any number of others have an `alias`:

```hcl
provider "google" {                 # default: google
  project = "example-net-prod"
  region  = "us-east1"
}

provider "google" {
  alias   = "europe_west1"          # google.europe_west1
  project = "example-app-prod"
  region  = "europe-west1"
}
```

Every resource uses exactly one configuration. By default it's the default configuration of
the provider named by the first word of its type (`google_...` uses `google`). Choose
another with the meta-argument `provider = google.europe_west1`. Data sources work the same
way.

Aliases are how you write anything that spans regions or projects: a VPC peering between
two regions, a regional bucket plus a global DNS record, resources in a host project and a
service project.

### Passing configurations into modules

A module never configures providers itself (a module with its own `provider` blocks can't
be used with `count`, `for_each` or `depends_on`, and is hard to remove). It receives them
from its caller:

- **Default configurations are inherited automatically.** If the caller has a default
  `local` configuration, the module's `local_file` resources use it unless told otherwise.
- **Aliased configurations are never inherited.** The caller passes them explicitly with
  the `providers` map, which says "inside the module, this name means that configuration of
  mine":

```hcl
module "stack_europe" {
  source = "./modules/regional-stack"
  providers = {
    google        = google.europe_west1   # the module's default google
    google.global = google                # the module's google.global
  }
}
```

A module that needs **more than one** configuration of the same provider declares the extra
names with `configuration_aliases`, in its `required_providers`:

```hcl
terraform {
  required_providers {
    google = {
      source                = "hashicorp/google"
      version               = "~> 6.0"
      configuration_aliases = [google.global]
    }
  }
}

resource "google_dns_record_set" "region" {
  provider = google.global
  # ...
}
```

Callers must then pass `google.global`; leaving it out is an error. Old modules did the same
thing with empty `provider "google" { alias = "global" }` blocks ("proxy configurations");
current Terraform warns `Redundant empty provider block` and asks for
`configuration_aliases` instead.

### Why there is no loop over regions (in Terraform)

The natural thing to write is "for each region, configure a provider and instantiate the
stack". In Terraform 1.x you can't:

- A `provider` block can't have `for_each` or `count`. Terraform 1.17 rejects it:
  `The provider argument name "for_each" is reserved for use by Terraform in a future
  version.`
- A module block's `providers` map is static: the same mapping applies to every instance
  of a module with `for_each`. `each.key` can't pick a different configuration.

So a multi-region root module in Terraform has **one provider block and one module block per
region**. It's repetitive but explicit, and code generation (a template, Terragrunt, or a
`.tf.json` generator, below) is the usual way to keep it in step. HCP Terraform **Stacks**
are HashiCorp's newer answer for repeating a configuration across regions and accounts; they
use a separate configuration language and run in HCP Terraform.

**OpenTofu** (the open source fork of Terraform, maintained under the Linux Foundation) did
add this: since OpenTofu 1.9, an aliased provider block can use `for_each`, and a resource or
module instance picks an instance with a key, roughly
`provider = google.by_region[each.key]`. The values the loop uses must be known before
planning, and removing a region takes an extra apply, because a provider instance has to
outlive the resources it manages. If your team runs OpenTofu, this is one of the reasons;
code that uses it won't run on Terraform.

### Proving which configuration a resource used

The plan JSON records the configuration behind every resource. In
`configuration.root_module.module_calls.<name>.module.resources[]`, each resource has a
`provider_config_key`, already resolved to the **root module's** configuration it was given:

```
module.east.random_pet.cluster -> random.east
module.east.random_id.dns      -> random.shared
```

State records the same thing per resource, as the full provider address:
`provider["registry.terraform.io/hashicorp/random"].east`. That is also why removing an
aliased provider block while resources still use it fails: Terraform needs that exact
configuration to destroy them. Remove the resources first, then the block.

### How providers work underneath

Terraform core and each provider are separate programs:

1. `terraform init` reads `required_providers`, asks the registry (or a mirror) for a version
   that matches the constraint, downloads the binary into `.terraform/providers/`, and
   records version and checksums in `.terraform.lock.hcl`.
2. For each operation, core **starts the provider binary as a child process** and talks to it
   over **gRPC** on a local socket (the plugin protocol, currently version 5 or 6). With
   `TF_LOG=debug` you can see `starting plugin` and `plugin process exited` for each one.
3. Core first asks for the provider's **schema**: every resource, data source, ephemeral
   resource and function, with each attribute's type and whether it is required, optional,
   computed, sensitive or write-only. `terraform providers schema -json` prints it. This is
   what `validate` checks against.
4. During plan and apply, core calls RPCs such as `ConfigureProvider`, `ReadResource`
   (refresh), `PlanResourceChange` and `ApplyResourceChange`, sending and receiving values
   in that schema. Core does the graph, the ordering and the state; the provider only knows
   how to turn one resource's desired values into API calls.

Providers are written in Go. New ones use the **Terraform Plugin Framework**: you implement
Go interfaces for the provider (`Metadata`, `Schema`, `Configure`, `Resources`,
`DataSources`, `Functions`) and for each resource (`Schema`, `Create`, `Read`, `Update`,
`Delete`, optionally `ImportState`), using framework types such as `types.String` that can
be null or unknown. A taste of a resource's `Create`:

```go
func (r *topicResource) Create(ctx context.Context, req resource.CreateRequest, resp *resource.CreateResponse) {
    var plan topicModel                        // struct with `tfsdk:"name"` tags
    resp.Diagnostics.Append(req.Plan.Get(ctx, &plan)...)
    if resp.Diagnostics.HasError() {
        return
    }
    t, err := r.client.CreateTopic(ctx, plan.Name.ValueString())
    if err != nil {
        resp.Diagnostics.AddError("creating topic", err.Error())   // never log.Fatal
        return
    }
    plan.ID = types.StringValue(t.ID)          // computed by the server
    resp.Diagnostics.Append(resp.State.Set(ctx, plan)...)
}
```

Errors go back as **diagnostics**, so Terraform can show them and keep state consistent;
anything the API normalises (case, whitespace, ordering) has to be normalised the same way
in `Create`, `Read` and `Update`, or every plan shows a perpetual diff. Locally built
providers are used through `dev_overrides` in `~/.terraformrc`. Most platform engineers
never write a provider, but reading one is how you settle "is this a Terraform bug or a
provider bug?"

### Newer features worth knowing

- **Provider-defined functions** (Terraform 1.8+): providers can ship pure functions,
  called as `provider::<name>::<function>(...)`, for example
  `provider::local::direxists(path)`. The provider must be in `required_providers`.
- **Ephemeral resources** (1.10+): `ephemeral "google_secret_manager_secret_version" "db"`
  or `ephemeral "random_password" "bootstrap"` produce values for one run only, never
  stored in plan or state. They can feed provider configuration, ephemeral variables and
  outputs, and write-only arguments.
- **Write-only arguments** (1.11+): arguments such as `secret_data_wo` or `password_wo` that
  are sent to the provider and never stored; usually paired with a `..._wo_version` you bump
  to rotate.
- **Actions and list resources** (1.14+): provider-defined operations that aren't CRUD
  (the local provider ships a `local_command` action) and `terraform query` for listing
  existing infrastructure. Both are new; check the docs for your version before relying on
  them.

### Alternative interfaces

Terraform is a CLI plus a language, and both sides can be replaced:

- **Machine-readable output.** `-json` on `plan`, `apply`, `validate`, `show`, `output`
  gives a documented, versioned format (single JSON documents, or JSON Lines events for the
  long-running commands). Every wrapper, from Atlantis to policy tools, is built on it. In
  Go, `hashicorp/terraform-exec` and `hashicorp/terraform-json` do the plumbing.
- **JSON configuration.** Files ending `.tf.json` are configuration too, with the same
  blocks as JSON objects. Expressions go inside `"${...}"` strings and comments go in a
  `"//"` key. Meant for code that generates configuration, for example the one-block-per-region
  boilerplate above.
- **CDK for Terraform (CDKTF)** let you write configuration in TypeScript, Python, Go and
  others, then synthesise JSON for Terraform. HashiCorp deprecated it on 10 December 2025
  and no longer maintains it; don't start new work on it, and expect to migrate existing
  CDKTF code to HCL or another tool.
- **OpenTofu** is a drop-in fork for most configurations, with its own additions: state and
  plan **encryption** (1.7+), `.tofu` files that override same-named `.tf` files only under
  OpenTofu (1.8+), variables usable in backend and module `source` settings (1.8+), and
  provider `for_each` (1.9+). Using any of them ties the code to OpenTofu.
- **Pulumi** and **Terragrunt** are the other common choices: Pulumi as a different
  engine with general-purpose languages, Terragrunt as a wrapper that generates
  per-environment Terraform/OpenTofu runs.

## Try it

You need the `hashicorp/random` and `hashicorp/local` providers (registry access once).

**1. A module that needs two configurations.** `modules/stack/main.tf`:

```hcl
terraform {
  required_providers {
    random = {
      source                = "hashicorp/random"
      version               = "~> 3.6"
      configuration_aliases = [random.shared]
    }
  }
}

variable "region" {
  type = string
}

resource "random_pet" "cluster" {
  keepers = { region = var.region }
}

resource "random_id" "dns" {
  provider    = random.shared
  byte_length = 2
}

ephemeral "random_password" "bootstrap" {
  length = 16
}
```

**2. A root that uses it twice.** `main.tf`:

```hcl
terraform {
  required_version = ">= 1.9.0"
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

provider "random" {
  alias = "east"
}

provider "random" {
  alias = "west"
}

provider "random" {
  alias = "shared"
}

module "east" {
  source = "./modules/stack"
  region = "us-east1"
  providers = {
    random        = random.east
    random.shared = random.shared
  }
}

module "west" {
  source = "./modules/stack"
  region = "us-west1"
  providers = {
    random        = random.west
    random.shared = random.shared
  }
}

output "has_modules_dir" {
  value = provider::local::direxists("${path.module}/modules")
}
```

(`random` has no settings, so the aliases differ only by name. With `google`, each would
set `region` and `project`.)

```bash
terraform init
terraform providers
terraform plan -out=p.tfplan
terraform show -json p.tfplan | jq -r '.configuration.root_module.module_calls | to_entries[]
  | .key as $m | .value.module.resources[]
  | "module.\($m).\(.address) -> \(.provider_config_key)"'
```

Expect each `random_pet.cluster` on its own region's configuration and both `random_id.dns`
on `random.shared`.

```bash
terraform apply p.tfplan
jq -r '.resources[] | "\(.module).\(.type).\(.name) \(.provider)"' terraform.tfstate
```

The output `has_modules_dir = true` came from a provider function. The ephemeral password
appears nowhere in the state file.

**3. Try to loop.** Add `for_each = toset(["a", "b"])` to the `random.east` provider block
and run `terraform validate`. Expect `Reserved argument name in provider block`. Remove it.

**4. Look underneath.**

```bash
terraform providers schema -json \
  | jq -r '.provider_schemas["registry.terraform.io/hashicorp/random"].resource_schemas.random_pet.block.attributes | keys | join(" ")'
TF_LOG=debug terraform plan 2>&1 | grep -E 'starting plugin|plugin process exited' | head -4
```

The first prints `id keepers length prefix separator`, the schema core validates against.
The second shows core starting each provider as a separate process and stopping it.

**5. Configuration as JSON.** Create `generated.tf.json`:

```json
{
  "//": "Generated by a script. Do not edit by hand.",
  "variable": {
    "regions": {
      "type": "list(string)",
      "default": ["us-east1", "us-west1"]
    }
  },
  "resource": {
    "terraform_data": {
      "from_json": {
        "input": "built for ${length(var.regions)} regions"
      }
    }
  }
}
```

`terraform plan` shows `terraform_data.from_json` with `input = "built for 2 regions"`: the
JSON file is just more configuration in the same module.

## Common mistakes

- **Expecting aliased configurations to be inherited.** A module resource with no
  `providers` mapping silently uses the caller's *default* configuration: the stack for
  europe-west1 gets built in the default region.
- **Missing `configuration_aliases`.** The caller passes `google.global`, but the module
  never declared it. Terraform only warns (`Reference to undefined provider`) and guesses
  what you meant, so the mistake survives review. Declare every extra configuration a module
  needs, so a caller that forgets to pass it gets an error instead.
- **`provider` blocks inside reusable modules.** The module can't be used with
  `for_each`/`count`, and removing it from a configuration fails because its provider
  configuration goes away with it.
- **One module block with `for_each` over regions.** All instances get the same
  provider mapping; every region's resources land in one region.
- **Deleting an aliased provider block before its resources.** Terraform can't plan to
  destroy them: `Provider configuration not present`. Remove the resources (or `removed`
  blocks) first.
- **Assuming OpenTofu-only syntax works in Terraform** (provider `for_each`, `.tofu`
  files, state encryption blocks), or the reverse.
- **Starting new work on CDKTF.** It is deprecated and unmaintained.

## Practice more

- [drills/c9-terraform-write-module](../drills/c9-terraform-write-module/): build a module
  to a contract, then think about which provider configurations it should take from its
  caller.

## AWS ↔ GCP

| Concern | AWS | GCP |
|---|---|---|
| What an alias usually varies | `region`, and `assume_role` for another account | `region`/`zone` and `project`, or `impersonate_service_account` |
| Global pieces needing a separate configuration | Route 53 and IAM are global, but ACM certificates for CloudFront must be in `us-east-1` | Cloud DNS zones and org-level IAM often live in a host or networking project |
| Typical alias names | `aws.us_east_1`, `aws.dns`, `aws.security_account` | `google.europe_west1`, `google.host_project` |
| Default metadata per configuration | `default_tags` | `default_labels` |

## Check yourself

1. A child module uses `google_compute_subnetwork` without any `providers` mapping from the
   caller, and the caller has `google` and `google.europe_west1`. Which one does the module
   use?
2. Why can't you write one `module "stack" { for_each = var.regions ... }` that puts each
   region's stack on its own provider configuration in Terraform 1.17? What are your
   options?
3. Where in the plan JSON do you find which provider configuration a module's resource
   uses, and what does it look like?
4. What does Terraform core do, and what does the provider do, during `terraform apply`?
5. Name two features that would tie a configuration to OpenTofu.
6. What is `configuration_aliases` for, and what did it replace?

<details>
<summary>Answers</summary>

1. The default `google`. Default configurations are inherited; aliased ones never are.
2. Provider blocks can't use `for_each` (the argument is reserved), and a module block's
   `providers` map is the same for every instance. Options: one provider block and one
   module block per region (possibly generated), HCP Terraform Stacks, or OpenTofu 1.9+
   with provider `for_each`.
3. `configuration.root_module.module_calls.<call>.module.resources[].provider_config_key`,
   for example `random.east`, resolved to the root module's configuration. State has it too,
   as `provider["registry.terraform.io/hashicorp/random"].east`.
4. Core loads configuration and state, builds the dependency graph, decides the actions,
   orders and parallelises them, and writes state. For each resource it calls the provider
   (a separate process, over gRPC) to plan and apply that one change; the provider turns
   it into API calls and returns the new values.
5. Any two of: provider `for_each`, state/plan encryption, `.tofu` files, variables in
   backend or module `source` configuration.
6. It declares that a module expects extra, aliased configurations of a provider from its
   caller (for example `google.global`), so callers must pass them in `providers`. It
   replaced empty "proxy" `provider` blocks inside modules.

</details>

## The challenge

[challenge/README.md](challenge/README.md): turn a single-region root module into three
regional stacks plus a global configuration, with every resource on the right provider
configuration, graded from the plan JSON.

## Further reading

- *Terraform in Depth* (Hafner), ch. 10 "Advanced Terraform topics", ch. 11 "Alternative
  interfaces", ch. 12 "Terraform providers".
- Provider configuration and aliases:
  <https://developer.hashicorp.com/terraform/language/providers/configuration>
- Providers within modules (`configuration_aliases`, passing providers):
  <https://developer.hashicorp.com/terraform/language/modules/develop/providers>
- JSON output format: <https://developer.hashicorp.com/terraform/internals/json-format>
- JSON configuration syntax: <https://developer.hashicorp.com/terraform/language/syntax/json>
- Plugin protocol and Plugin Framework:
  <https://developer.hashicorp.com/terraform/plugin/framework>
- Provider-defined functions:
  <https://developer.hashicorp.com/terraform/language/functions#provider-defined-functions>
- Ephemeral values and write-only arguments:
  <https://developer.hashicorp.com/terraform/language/manage-sensitive-data>
- CDK for Terraform (deprecation notice): <https://developer.hashicorp.com/terraform/cdktf>
- OpenTofu provider configuration (including `for_each`):
  <https://opentofu.org/docs/language/providers/configuration/>
- OpenTofu state encryption: <https://opentofu.org/docs/language/state/encryption/>
