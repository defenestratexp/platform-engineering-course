# l07 Testing and refactoring: `terraform test`, mocks, and changing addresses safely

By the end you can write a `terraform test` suite that checks a module's logic (with and
without real providers), judge whether a test suite would actually catch bugs, and
restructure a module (rename, split into submodules, adopt or drop resources) so that every
consumer's next plan is clean.

## Why it matters on a platform team

Platform teams publish modules that dozens of other teams call: networks, clusters,
projects, buckets. A bug in one of them ships to every consumer on their next upgrade, and a
careless refactor turns into a destroy-and-recreate in someone else's production. Tests are
what let the team change shared modules quickly; `moved`, `import` and `removed` are what
let it restructure them without an outage.

## Concepts

### What deserves a test

A test that passes a variable into a resource argument and asserts it comes back unchanged
tests the provider, not your module. Spend tests on **your logic**:

- Address maths (`cidrsubnet`), name building, label merging.
- `for` expressions and `for_each` keys: what gets created, keyed how.
- Conditionals and optional features: zero, one and many.
- Validation: inputs that must be rejected *and* inputs at the edge that must be accepted.
- For integration tests, behaviour: the endpoint answers, the generated credentials work.

### `terraform test`: the moving parts

`terraform test` (Terraform 1.6 and later) looks for `*.tftest.hcl` files in the module's
directory and in `tests/`. Each file is a sequence of **run blocks** against the module
under test:

```hcl
variables {                  # file-level inputs, used by every run
  team = "search"
  env  = "dev"
}

run "labels_come_from_inputs" {
  command = plan             # default is apply

  assert {
    condition     = local.labels == { team = "search", env = "dev" }
    error_message = "labels were ${jsonencode(local.labels)}"
  }
}
```

What happens when you run it:

1. Terraform loads the module under test (the current directory) and the test files, in
   alphabetical order of file name.
2. For each file, the runs execute **in order**, sharing one in-memory state. A run with
   `command = apply` really creates resources (with real providers, that means real
   infrastructure), and the next run sees them as existing.
3. Each `assert` is evaluated after the run's plan or apply. Assertions can reference
   outputs (`output.name`), resources (`random_id.suffix.hex`), locals and variables of the
   module under test.
4. After the last run in a file, Terraform **destroys** everything the file created, in
   reverse order. If a destroy fails, it tells you which resources are left behind.
5. If a run fails, later runs in the same file are skipped.

`run` blocks can override `variables`, set `command`, and point at a different
configuration with a nested `module { source = "./tests/setup" }` block (to create
prerequisites, or to test an example root module that calls yours). Newer releases add
`state_key` (give a run its own state) and a file-level `test { parallel = true }` for
running independent runs side by side.

### plan or apply

`command = plan` is fast and creates nothing, but only values known at plan time can be
checked. An attribute the provider computes on create (an ID, a random suffix) is
**unknown** during plan, and an assertion that needs it fails with:

```
Error: Unknown condition value
...
Condition expression could not be evaluated at this time. This means you have
executed a `run` block with `command = plan` and one of the values your
condition depended on is not known until after the plan has been applied.
```

That is a bug in the test, not the module. Either assert on something known at plan
time, use `command = apply`, or mock the provider. (Terraform does know a little about some
unknown values: `"search-dev-${unknown}"` is known to be non-empty and to start with
`search-dev-`, so `output.name != ""` evaluates even in a plan. Don't rely on that for real
assertions.)

### Testing that bad input is rejected: `expect_failures`

```hcl
run "rejects_unknown_env" {
  command   = plan
  variables { env = "qa" }

  expect_failures = [var.env]
}
```

The run **passes** only if the validation of `var.env` fails. `expect_failures` can also
list `check` blocks, resource and output preconditions/postconditions. If the run fails for
any *other* reason (a different error, an unknown value), the run fails, which is what you
want: a validation that never fires and a module that crashes for another reason are
both bugs.

### Mocks and overrides (Terraform 1.7 and later)

A **mock provider** replaces a real provider for one test file. No plugin calls are made,
nothing is created, and computed attributes get generated values (strings get random
characters, numbers 0, booleans false, lists and maps empty), or the defaults you give:

```hcl
mock_provider "random" {
  mock_resource "random_id" {
    defaults = {
      hex = "abc123"
    }
  }
}
```

With that, `command = apply` runs in milliseconds and `random_id.suffix.hex` is always
`abc123`, so you can assert on exact names. For `google` or `aws`, mocks let you test a
module's logic in CI without any cloud credentials.

**Overrides** replace the values of one specific address, at file or run level:

```hcl
run "with_known_suffix" {
  override_resource {
    target = random_id.suffix
    values = { hex = "beef01" }
  }
  ...
}
```

There are also `override_data` (for data sources, handy when the real lookup needs an API)
and `override_module` (replace a child module's outputs). Two things to know:

- Overrides and mocks supply values when a resource is **created** (or a data source read).
  In a later run of the same file, a resource that already exists in that file's state
  keeps the values it got earlier.
- Mocks drift from reality. A mocked test proves your logic is consistent with the values you
  invented; keep a few integration tests with real providers.

### Is the suite any good? Mutation testing

Coverage tools don't exist for HCL, but there is a better question to ask of a test suite:
**would it fail if the module were wrong?** Mutation testing answers it directly. Make a copy
of the module, introduce one small bug (change `cidrsubnet(var.cidr, 2, i)` to `3`, drop a
validation condition, change a key format), and run the suite. If it still passes, the
mutant "survived", and you have found a bug your tests can't see. The challenge grades your
tests this way.

### Terratest and other options

**Terratest** is a Go library: a `*_test.go` file builds `terraform.Options`, calls
`terraform.InitAndApply`, reads outputs with `terraform.Output`, checks real behaviour (an
HTTP endpoint with retries, a GCS object, a Kubernetes pod), and always
`defer terraform.Destroy(...)`. It suits integration tests that need real-world checks and
any Terraform version; it needs Go skills on the team. Two rules apply to any test that
creates real infrastructure:

- **Random names** (a `random_string` suffix) so concurrent CI runs don't collide, and
  **timeouts** at both the test runner (`go test -timeout`, default 10 minutes) and the CI
  job, with room left for the destroy.
- A **dedicated test project or account** with budget alerts, cleaned on a schedule. A
  killed test leaves resources behind.

### Refactoring: the address is the identity

As f08 showed, Terraform identifies everything by address. Any change to an address is a
destroy plus a create unless you tell Terraform otherwise. The tools, all declared in
configuration so they're reviewed and apply the same way to every state:

- **`moved { from = ... to = ... }`**: the object at the old address is now at the new one.
  Works for renames, for `count`/`for_each` changes (one block per instance), for moving a
  resource **into or out of a module** (`to = module.layout.terraform_data.this` moves all
  instances of a resource at once), and for renaming a module call
  (`from = module.net`, `to = module.network`).
- **`import { to = ..., id = ... }`** (1.5+): adopt an existing object, for example a bucket
  someone created by hand: `import { to = google_storage_bucket.logs, id = "example-logs" }`.
  `terraform plan -generate-config-out=generated.tf` writes a first draft of its resource
  block.
- **`removed { from = ...  lifecycle { destroy = false } }`** (1.7+): stop managing an
  object without destroying it, for example when it moves to another team's configuration.

Where the `moved` block goes matters. A block inside a module can only talk about addresses
**inside that module** (and its children from the same package): the module's own rename (`terraform_data.subnet` to
`module.layout.terraform_data.this`) belongs in the module, so every consumer gets it on
upgrade. A rename of the module *call* (`module.net` to `module.network`) is in the
consumer's code, so its `moved` block lives there. Terraform chains them: a consumer's
`module.net.terraform_data.subnet["a"]` ends up at
`module.network.module.layout.terraform_data.this["a"]`.

How long to keep a `moved` block: until every state that might still hold the old address
has been applied with it. For a shared module, that means at least until the next major
version, and many teams keep them forever. Deleting one early brings the destroy-and-create
back for whoever upgrades late.

### Internal vs external refactoring

An **internal** refactor keeps the module's variables and outputs the same: renaming
resources, splitting files, extracting submodules. Tests that check the interface should not
need to change, which is a good reason to write them that way. An **external** refactor
changes the interface (renaming a variable, changing an output's type). Do it with
**expand and contract**: add the new variable, keep the old one as deprecated (default
`null`, a local that uses whichever is set), release, and remove the old one only in the
next major version.

## Try it

You need the `hashicorp/random` provider (registry access once).

**1. A module to test.** In `bucket-name/main.tf`:

```hcl
terraform {
  required_version = ">= 1.9.0"
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

variable "team" {
  type = string
}

variable "env" {
  type = string
  validation {
    condition     = contains(["dev", "stage", "prod"], var.env)
    error_message = "env must be dev, stage or prod."
  }
}

locals {
  labels = {
    team = var.team
    env  = var.env
  }
}

resource "random_id" "suffix" {
  byte_length = 3
}

resource "terraform_data" "bucket" {
  input = {
    name   = "${var.team}-${var.env}-${random_id.suffix.hex}"
    labels = local.labels
  }
}

output "name" {
  value = terraform_data.bucket.input.name
}
```

**2. Tests with the real provider.** `bucket-name/tests/unit.tftest.hcl`:

```hcl
variables {
  team = "search"
  env  = "dev"
}

run "labels_come_from_inputs" {
  command = plan

  assert {
    condition     = local.labels == { team = "search", env = "dev" }
    error_message = "labels were ${jsonencode(local.labels)}"
  }
}

run "rejects_unknown_env" {
  command = plan

  variables {
    env = "qa"
  }

  expect_failures = [var.env]
}

run "name_has_suffix" {
  assert {
    condition     = can(regex("^search-dev-[0-9a-f]{6}$", output.name))
    error_message = "name was ${output.name}"
  }
}
```

**3. A mocked test.** `bucket-name/tests/mocked.tftest.hcl`:

```hcl
mock_provider "random" {
  mock_resource "random_id" {
    defaults = {
      hex = "abc123"
    }
  }
}

variables {
  team = "search"
  env  = "prod"
}

run "exact_name_with_mock" {
  assert {
    condition     = output.name == "search-prod-abc123"
    error_message = "name was ${output.name}"
  }
}
```

```bash
cd bucket-name
terraform init
terraform test
```

Expect both files to pass, `Success! 4 passed, 0 failed.`, with a "tearing down" line per
file.

**4. See the plan-time limit.** Add a run with `command = plan` that asserts
`startswith(output.name, "search-dev-x")`. Expect `Error: Unknown condition value`. Delete it.

**5. Make a mutant.** Change `contains(["dev", "stage", "prod"], var.env)` to
`contains(["dev", "stage", "prod", "qa"], var.env)` and run `terraform test`. The
`rejects_unknown_env` run fails: your suite caught the mutant. Now change
`byte_length = 3` to `2`: `name_has_suffix` catches it, the mocked test doesn't. Put both
back.

**6. Refactor without destroying.** In a new directory, `main.tf`:

```hcl
resource "terraform_data" "orders_queue" {
  input = "orders"
}

resource "terraform_data" "legacy_topic" {
  input = "legacy"
}
```

```bash
terraform init && terraform apply -auto-approve
```

Now move the queue into a module and hand the topic over to another team. Create
`modules/queue/main.tf`:

```hcl
variable "name" {
  type = string
}

resource "terraform_data" "this" {
  input = var.name
}
```

and replace `main.tf` with:

```hcl
module "orders" {
  source = "./modules/queue"
  name   = "orders"
}

moved {
  from = terraform_data.orders_queue
  to   = module.orders.terraform_data.this
}

removed {
  from = terraform_data.legacy_topic

  lifecycle {
    destroy = false
  }
}
```

```bash
terraform init && terraform plan
```

Expect `terraform_data.orders_queue has moved to module.orders.terraform_data.this`,
`terraform_data.legacy_topic will no longer be managed by Terraform, but will not be
destroyed`, and `Plan: 0 to add, 0 to change, 0 to destroy.` Apply, and
`terraform state list` shows only `module.orders.terraform_data.this`.

## Common mistakes

- **Pass-through tests.** Asserting that `var.name` ends up in `name` tests the provider.
- **Only happy paths.** No `expect_failures` runs, so a validation that was deleted goes
  unnoticed.
- **Only one side of a boundary.** Testing that `/8` is rejected says nothing about `/21`.
  Test just inside and just outside each limit.
- **Plan-mode assertions on computed values.** `Unknown condition value`: use apply or a
  mock.
- **Expecting an override to change an existing resource.** Mock and override values apply
  at creation; a later run in the same file keeps the earlier values.
- **Tests welded to internals.** Assertions on `terraform_data.subnet[...]` break on every
  internal rename. Assert on outputs where you can.
- **`moved` in the wrong module.** A module's `moved` blocks can only name addresses inside
  that module, so a module can't rename its own call; that belongs in the consumer. And a
  consumer can't reach into a module installed from a registry or git with `moved`
  (Terraform rejects moves across module packages), so a shared module's internal renames
  must ship inside the module.
- **`terraform state mv` instead of `moved`.** It works once, on one state, and leaves no
  trace for the other twenty states that need the same change.
- **Deleting `moved` blocks during cleanup.** Consumers who haven't upgraded yet get the
  destroy.
- **Real-infrastructure tests without random names, timeouts or a cleanup job.** Collisions
  between CI runs, and leaked resources that bill until someone notices.

## Practice more

- [drills/c3-terraform-refactor-destroys](../drills/c3-terraform-refactor-destroys/): a
  "pure refactor" into a module that wants to delete production.
- [drills/c10-terraform-count-to-foreach](../drills/c10-terraform-count-to-foreach/): switch
  `count` to `for_each` without rotating everyone's password.

## AWS ↔ GCP

| Concern | AWS | GCP |
|---|---|---|
| Mocking the provider in `terraform test` | `mock_provider "aws" {}` | `mock_provider "google" {}` |
| Data source often overridden in tests | `aws_availability_zones`, `aws_caller_identity` | `google_compute_zones`, `google_client_config`, `google_project` |
| `import` id for a bucket | the bucket name | the bucket name (or `project/name`) |
| Isolated place for integration tests | a dedicated sandbox account, cleaned with aws-nuke | a dedicated (or per-run) project, deleted afterwards |
| Names that stay reserved after deletion | Secrets Manager secrets (recovery window), S3 bucket names globally | project IDs (about 30 days), KMS key rings and keys (never deleted) |

## Check yourself

1. Your plan-mode run fails with `Unknown condition value`. Is the module broken? What are
   your options?
2. What does `expect_failures = [var.cidr]` assert, and when does the run fail?
3. A teammate says "our suite has 30 assertions, it must be good". How would you find out?
4. You rename a resource inside a shared module and wrap it in a child module. Where does the
   `moved` block go, and what does it say?
5. A consumer renames `module "net"` to `module "network"` at the same time. Does the
   module's `moved` block still work?
6. When would you use `removed` with `destroy = false` rather than deleting the block?

<details>
<summary>Answers</summary>

1. No. The assertion uses a value only known after apply. Assert on something known at
   plan time, switch the run to `command = apply`, or use a mock provider or an override
   with known values.
2. That planning with this run's inputs makes the validation of `var.cidr` fail. The run
   fails if the validation passes, or if anything else fails instead.
3. Mutation testing: plant small realistic bugs in a copy of the module (an off-by-one, a
   removed validation, a changed key) and check that the suite fails on each. Every mutant
   that survives is a bug the 30 assertions can't see.
4. In the module itself, because both addresses are inside it:
   `moved { from = terraform_data.subnet  to = module.layout.terraform_data.this }`. That
   moves every instance at once, keys included.
5. Yes, if the consumer adds its own `moved { from = module.net  to = module.network }`.
   Terraform applies both and chains them, so the old instance ends up at
   `module.network.module.layout.terraform_data.this[...]`.
6. When the real object must keep existing but this configuration should stop managing it:
   it's moving to another team's state (which will `import` it), or it will be managed by
   hand. Deleting the block would destroy it.

</details>

## The challenge

[challenge/README.md](challenge/README.md): write the missing tests for a subnet-layout
module, graded by whether they catch six planted bugs, then restructure the module so a
consumer's existing state plans clean.

## Further reading

- *Terraform in Depth* (Hafner), ch. 9 "Testing and refactoring".
- `terraform test`: <https://developer.hashicorp.com/terraform/language/tests>
- Mocks and overrides: <https://developer.hashicorp.com/terraform/language/tests/mocking>
- `terraform test` command: <https://developer.hashicorp.com/terraform/cli/commands/test>
- Refactoring with `moved`:
  <https://developer.hashicorp.com/terraform/language/modules/develop/refactoring>
- `import` blocks: <https://developer.hashicorp.com/terraform/language/import>
- `removed` blocks: <https://developer.hashicorp.com/terraform/language/resources/syntax#removing-resources>
- Terratest: <https://terratest.gruntwork.io/docs/>
