# l05 Quality gates: fmt, validate, lint, scan and policy on the plan

By the end you can build the checks that stand between a Terraform pull request and `main`:
formatting, validation, linting, security scanning, documentation, and your own policy
rules evaluated against the plan, and you can say which of them would have caught a given
mistake.

## Why it matters on a platform team

A platform team that owns hundreds of root modules can't review every line by eye, and it
shouldn't try: reviewers' attention belongs on design and risk, not on indentation or on
remembering that every bucket needs a `cost-center` label. The gate is how the team's rules
get applied the same way to every repository, every time, including the 2 a.m. hotfix.
When a public bucket or an unlabelled project reaches production, the first question in the
postmortem is "why didn't CI catch it?"

## Concepts

### What a gate is, and what it is not

A **quality gate** is a set of checks that must pass before a change can merge. In practice
it is a script (or a `make` target) that CI runs on every pull request, and that branch
protection requires to be green.

Two properties make a gate useful:

- **It runs the same commands everywhere.** The developer's laptop, the pre-commit hook and
  CI call the same script. If CI runs something different from what people run locally,
  "works on my machine" comes back.
- **Its result is a clear exit code and a readable report.** CI only understands exit codes.
  People only understand the report. A gate that prints 400 lines and exits 0 is worse than
  no gate.

A gate is not a test suite. It checks that the code is well formed and follows the rules;
it doesn't check that the module does what it promises. That is testing (l07).

### The layers, cheapest first

Order the checks so the cheap, certain ones run first and stop the expensive ones from
running on code that doesn't even parse.

| Layer | Tool | Needs | Catches |
|---|---|---|---|
| Format | `terraform fmt -check` | nothing | style drift, noisy diffs |
| Validate | `terraform validate` | `init -backend=false` | syntax, bad references, wrong types, unknown arguments |
| Lint | TFLint + rulesets | `tflint --init` for plugins | deprecated syntax, unused declarations, provider-specific mistakes (invalid machine types) |
| Static security | Trivy (`trivy config`), Checkov | the files | known insecure settings written in the code |
| Docs | `terraform-docs --output-check` | the files | README input/output tables that no longer match the code |
| Plan policy | your rules over `terraform show -json` | a plan, so credentials in real life | rules that depend on values, including the ones callers pass in |
| Tests | `terraform test`, Terratest | providers, sometimes real infrastructure | behaviour (l07) |

### fmt: one canonical style

`terraform fmt` rewrites files into the canonical style: two-space indents, aligned `=` in a
block, consistent spacing. With `-check` it changes nothing and instead lists the files that
would change, and exits non-zero (3 on current versions) if there are any. `-recursive`
walks subdirectories; without it only the current directory is checked.

The reason to enforce it is not taste. If formatting is left to people, every pull request
carries whitespace changes, and real changes hide in the noise.

### validate: the language, not the cloud

`terraform validate` loads every file of one module, checks syntax, resolves references,
and checks argument names and types against the provider schemas. It needs an initialised
directory, because the schemas come from the provider plugins. Use
`terraform init -backend=false`: it downloads providers and modules but doesn't touch the
backend, so it needs no state credentials.

What validate does **not** do:

- It doesn't call any cloud API. A machine type that doesn't exist, a region your project
  can't use, or a bucket name that's taken all pass validate.
- It doesn't read variable values. Variable `validation` blocks are checked during plan,
  when values exist.
- It works on **one module directory**. In a repository with many root modules, the gate
  has to find each root and validate each one. Child modules are validated through the roots
  that call them.

### Lint: TFLint and rulesets

TFLint is a linter with plugins called **rulesets**. The `terraform` ruleset is bundled but
only runs when you enable it in `.tflint.hcl`:

```hcl
plugin "terraform" {
  enabled = true
  preset  = "recommended"   # or "all", which also demands descriptions and types everywhere
}

plugin "google" {
  enabled = true
  version = "0.x.y"         # pin the ruleset like a provider
  source  = "github.com/terraform-linters/tflint-ruleset-google"
}
```

`tflint --init` downloads the plugins; `tflint --recursive` lints every module below the
current directory. The provider rulesets know things validate can't: that `n9-standard-4`
is not a machine type, that a region name is misspelled. When a finding is deliberate,
silence that one line with a comment (`# tflint-ignore: <rule> -- reason`) rather than
disabling the rule for the whole repository.

### Static security scanning: Trivy and Checkov

Trivy (`trivy config .`, which absorbed the older tfsec) and Checkov (`checkov -d .`) read
your `.tf` files and match them against hundreds of known-bad patterns: a bucket readable by
`allUsers`, a firewall rule open to `0.0.0.0/0`, a database without backups, a cluster
without private nodes. They run offline and in seconds. Their rule sets overlap but are not
the same, and both are free, so many teams run both.

Each finding has an ID (`GCP-0001` in Trivy for a publicly readable bucket, `CKV_GCP_...`
in Checkov). An intentional exception goes next to the code with its reason, for example
`#checkov:skip=<ID>:public website assets, approved in SEC-123`. An exception without a
reason can't be audited later.

The limit of static scanning: it reads the **code**, not the **values**. If a module has
`variable "public" { default = false }` and one caller passes `public = true`, a scanner
looking at the module sees only the default. Some scanners try to follow simple variable
values; none can follow everything (values computed from data sources, from other modules'
outputs, from `-var` flags in CI).

### Policy on the plan

The plan knows the values. `terraform show -json <planfile>` turns a saved plan into a JSON
document; the part you mostly care about is `resource_changes`, one entry per resource
instance:

```json
{
  "address": "module.assets.terraform_data.bucket",
  "module_address": "module.assets",
  "type": "terraform_data",
  "name": "bucket",
  "change": {
    "actions": ["create"],
    "before": null,
    "after": { "input": { "kind": "gcs_bucket", "labels": { "team": "web" } } },
    "after_unknown": { "output": true },
    "after_sensitive": {}
  }
}
```

- `address` is the full instance address, module path and `for_each` key included. That is
  the name to put in a report.
- `change.actions` is a list: `["create"]`, `["update"]`, `["delete"]`, `["no-op"]`,
  `["read"]`, or two entries for a replace (`["delete","create"]`, or
  `["create","delete"]` with `create_before_destroy`). A rule that compares
  `actions == ["create"]` misses replaces.
- `after` is the planned value. Attributes not known until apply are missing from `after`
  and marked `true` in `after_unknown`. Decide what your rule does with an unknown value;
  "unknown means violation" is the safe default for security rules.
- Sensitive values are still in `after` in plain text; `after_sensitive` only marks them.
  Treat plan JSON as a secret (see l06).

A policy check is then a filter over `resource_changes`. Real teams write these in Rego
(OPA, Conftest), Sentinel (HCP Terraform), Checkov (which can scan a plan JSON with
`checkov -f plan.json`), or a few lines of jq or Go. The language matters less than three
habits: evaluate the plan, not the source; report the full address; and test the rule
against examples that should fail as well as ones that should pass.

### Documentation that can't go stale

terraform-docs generates the inputs/outputs/resources tables from the code. In `inject`
mode it rewrites only the block between `<!-- BEGIN_TF_DOCS -->` and `<!-- END_TF_DOCS -->`
in the README. Developers run it to update; the gate runs
`terraform-docs --output-check` (a check-only twin), which fails if the README is stale.
Every chore that rewrites files should have a check-only twin for CI: `fmt` and `fmt -check`,
`terraform-docs` and `terraform-docs --output-check`.

### pre-commit: the same checks, earlier

The pre-commit framework runs hooks from `.pre-commit-config.yaml` on `git commit`. Hooks can
be local (call your gate script or `make` targets) or community ones such as
`terraform_fmt`, `terraform_validate`, `terraform_tflint` and `terraform_docs` from the
`pre-commit-terraform` project. pre-commit is a convenience, not an enforcement point:
anyone can skip it with `git commit --no-verify`. CI is the enforcement point.

### Conventions worth enforcing

- **File layout.** `versions.tf` (`terraform` block, `required_version`,
  `required_providers`), `variables.tf`, `outputs.tf`, `main.tf` (or files split by
  concern: `network.tf`, `iam.tf`). Terraform ignores file names; people don't.
- **Names.** Resource and variable names in `snake_case`; don't repeat the type in the name
  (`google_storage_bucket.logs`, not `google_storage_bucket.logs_bucket`).
- **Version pinning.** Every root and every module declares `required_version` and pins
  each provider in `required_providers`. Reusable modules allow a range (`~> 6.10` lets
  6.11 and later 6.x in); root modules can pin tightly. Commit `.terraform.lock.hcl` for root
  modules, so CI and laptops use the same provider builds.
- **Descriptions and types** on every variable and output, which TFLint's `all` preset
  enforces and terraform-docs turns into documentation.
- **Labels.** One set of required labels (owner team, cost centre, environment) applied
  everywhere. On GCP the google provider's `default_labels` (provider block) adds labels to
  every resource that supports them; on AWS the provider's `default_tags` does the same for
  tags. A policy check still has to confirm the result, because not every resource type
  supports them.

### Plan comments on pull requests

Most Terraform pipelines run a **speculative plan** on each pull request (a plan that is
never applied) and post a summary as a PR comment, so the reviewer sees
`Plan: 2 to add, 0 to change, 1 to destroy` next to the diff. Atlantis, HCP Terraform,
Spacelift and similar tools do this for you; in GitHub Actions or GitLab you post the output
of `terraform show -no-color plan.tfplan` yourself. Keep the comment short (summary plus
the changed resources; long plans exceed comment size limits), never post plan JSON, and
remember that the plan job needs read credentials for state and the cloud APIs, which on a
pull request from a fork is a security question (see l06).

## Try it

Uses only Terraform, jq and (optionally) TFLint and Trivy. `terraform_data` stands in for
cloud resources, so no credentials and no registry downloads are needed.

**1. A module and a root that uses it.**

```bash
mkdir -p gate-demo/modules/bucket gate-demo/live/dev && cd gate-demo
```

`modules/bucket/main.tf`:

```hcl
variable "name" {
  type        = string
  description = "Bucket name."
}

variable "labels" {
  type        = map(string)
  description = "Labels to put on the bucket."
  default     = {}
}

variable "public" {
  type        = bool
  description = "Grant read access to everyone on the internet."
  default     = false
}

# Stands in for google_storage_bucket plus its IAM binding.
resource "terraform_data" "bucket" {
  input = {
    kind        = "gcs_bucket"
    name        = var.name
    labels      = merge({ managed-by = "terraform" }, var.labels)
    iam_members = var.public ? ["allUsers"] : []
  }
}

output "name" {
  value       = terraform_data.bucket.output.name
  description = "Bucket name."
}
```

`live/dev/main.tf` (the last block is deliberately badly formatted):

```hcl
terraform {
  required_version = ">= 1.9.0"
}

module "assets" {
  source = "../../modules/bucket"
  name   = "dev-assets"
  labels = { team = "web" }
  public = true
}

module "logs" {
  source = "../../modules/bucket"
  name   = "dev-logs"
  labels = { team = "web", cost-center = "cc-1234" }
}

resource "terraform_data" "note" {
input = "hi"
}
```

**2. Format.**

```bash
terraform fmt -check -recursive; echo "exit $?"
terraform fmt -recursive
```

The first command prints `live/dev/main.tf` and `exit 3`. The second fixes it.

**3. Validate and plan, without a backend.**

```bash
cd live/dev
terraform init -backend=false -input=false
terraform validate
terraform plan -input=false -out=plan.tfplan
terraform show -json plan.tfplan > plan.json
jq -r '.resource_changes[] | "\(.address)  \(.change.actions | join(","))"' plan.json
```

Expect three `create` lines, including `module.assets.terraform_data.bucket`.

**4. Two policy rules in jq.** Public buckets:

```bash
jq -r '.resource_changes[]
  | select(.change.after.input | type == "object" and .kind == "gcs_bucket")
  | select(.change.after.input.iam_members | index("allUsers"))
  | .address' plan.json
```

prints `module.assets.terraform_data.bucket`. Required labels, in a file `labels.jq`:

```jq
.resource_changes[]
| select(.change.actions != ["delete"])
| .address as $addr
| (.change.after.input // null)
| select(type == "object" and has("kind"))
| (.labels // {}) as $l
| ["team", "cost-center"][]
| select(($l[.] // "") == "")
| "\($addr) missing label \(.)"
```

```bash
jq -r -f labels.jq plan.json
```

prints `module.assets.terraform_data.bucket missing label cost-center`. Note what a grep of
the source could not have done: the `public = true` and the missing label are in the
caller, and `merge()` in the module decides the final labels.

**5. Lint (optional, if TFLint is installed).** From `gate-demo/`:

```bash
cd ../..
cat > .tflint.hcl <<'EOF'
plugin "terraform" {
  enabled = true
  preset  = "recommended"
}
EOF
tflint --recursive --config="$PWD/.tflint.hcl"; echo "exit $?"
```

Expect one warning, `terraform "required_version" attribute is required`, for
`modules/bucket/main.tf`, and a non-zero exit. Add a `terraform { required_version = ... }`
block to the module and run it again.

**6. Static scanning (optional, if Trivy is installed).** Write a real
`google_storage_bucket` with a `google_storage_bucket_iam_member` whose `member` is
`"allUsers"` in an empty directory and run `trivy config .` there. No provider download is
needed; Trivy parses the HCL. Expect a HIGH finding "Bucket allows public access" and
several lower-severity ones, such as "Bucket has uniform bucket level access disabled".

## Common mistakes

- **`fmt -check` without `-recursive`.** Only the current directory is checked; every module
  below it is skipped and the gate stays green.
- **Validating only the repository root.** `terraform validate` in a directory with no `.tf`
  files succeeds and checks nothing. Find every root module and validate each.
- **Running `init` with the backend in CI's check job.** It needs state credentials the
  check job shouldn't have, and fails with `Error: Failed to get existing workspaces` or an
  authentication error. Use `init -backend=false`.
- **Rules that grep the source.** `grep allUsers` misses the caller that passes
  `public = true` and flags a comment that mentions `allUsers`. Evaluate the plan.
- **Ignoring replaces.** `select(.change.actions == ["create"])` skips `["delete","create"]`.
- **Treating unknown as absent.** A label whose value comes from another resource is
  missing from `after` and present in `after_unknown`. A rule that reads `after` alone
  reports a violation, or misses one.
- **Stopping at the first failure.** A gate that exits on the first problem makes people
  push five times to find five problems. Run every check, collect, then exit.
- **Exceptions without reasons.** `#checkov:skip=CKV_GCP_29` with no reason, or a rule
  disabled for the whole repo in `.tflint.hcl`, can't be reviewed a year later.
- **Plan JSON as a CI artifact.** It contains every sensitive value in plain text.

## Practice more

- [drills/c9-terraform-write-module](../drills/c9-terraform-write-module/): a module built
  to a spec, a good target for the conventions above.

## AWS ↔ GCP

| Concern | AWS | GCP |
|---|---|---|
| Metadata on resources | tags (case-sensitive keys, up to 128 chars) | labels (lowercase letters, digits, `_` and `-`; keys up to 63 chars) |
| Provider-wide defaults | `default_tags` in the `aws` provider block | `default_labels` in the `google` provider block (provider 5.0+) |
| TFLint ruleset | `tflint-ruleset-aws` | `tflint-ruleset-google` |
| "Public bucket" in scanners | S3 bucket policy with `Principal: "*"`, missing public access block | IAM member `allUsers` or `allAuthenticatedUsers`, uniform bucket-level access off |
| Native policy services | AWS Config rules, SCPs (after or outside Terraform) | Organization Policy constraints, `gcloud beta terraform vet` on plan JSON |

## Check yourself

1. Your gate runs `terraform validate` and it passes, yet the apply fails with "machine type
   does not exist". Why didn't validate catch it, and which layer could have?
2. Why should the gate run `init -backend=false` rather than a full `init`?
3. A module's `public` variable defaults to `false`; Trivy reports nothing; production has a
   public bucket. How, and which check would have caught it?
4. Your policy check uses `select(.change.actions == ["create"])`. What does it miss?
5. Which checks belong in a pre-commit hook, which in CI, and why both?
6. What is the risk of uploading `plan.json` as a build artifact or posting it in a PR?

<details>
<summary>Answers</summary>

1. validate only checks the configuration against the provider schema: the argument is a
   string, so any string passes. It never calls the cloud API. A provider-aware linter
   (TFLint with the google or aws ruleset) knows the valid machine types; failing that, the
   plan or the apply finds out.
2. A full init configures the backend, which needs credentials to read state. The format,
   validate and lint checks don't need state, and a check job running on every pull request
   should hold as few credentials as possible.
3. A caller passed `public = true`. Static scanners read the module code and see the
   default. A policy check over the plan JSON sees the final value of `iam_members` for that
   instance.
4. Replacements (`["delete","create"]` or `["create","delete"]`). It also skips updates,
   which matters if someone changes labels or IAM on an existing resource; usually you want
   every action except `delete`.
5. Fast, local checks (fmt, validate, lint, docs) in pre-commit, so people find problems
   before pushing. Everything in CI, because pre-commit can be skipped with `--no-verify` and
   isn't installed everywhere. CI is what branch protection enforces.
6. Plan JSON contains every value Terraform will write, including sensitive ones (passwords,
   keys) in plain text. Anyone who can read artifacts or the PR can read them.

</details>

## The challenge

[challenge/README.md](challenge/README.md): write the CI gate for a repository with several
root modules: formatting, validation per root, and two policy rules evaluated on the plan,
with a precise report and exit codes. It is graded against hidden repositories as well as
the one you can see.

## Further reading

- *Terraform in Depth* (Hafner), ch. 7 "Code quality and continuous integration".
- `terraform fmt`: <https://developer.hashicorp.com/terraform/cli/commands/fmt>
- `terraform validate`: <https://developer.hashicorp.com/terraform/cli/commands/validate>
- JSON output format (plan and state):
  <https://developer.hashicorp.com/terraform/internals/json-format>
- Style guide: <https://developer.hashicorp.com/terraform/language/style>
- Running Terraform in automation:
  <https://developer.hashicorp.com/terraform/tutorials/automation/automate-terraform>
- TFLint: <https://github.com/terraform-linters/tflint>
- Trivy misconfiguration scanning: <https://trivy.dev/latest/docs/scanner/misconfiguration/>
- Checkov: <https://www.checkov.io/>
- terraform-docs: <https://terraform-docs.io/>
- pre-commit hooks for Terraform: <https://github.com/antonbabenko/pre-commit-terraform>
