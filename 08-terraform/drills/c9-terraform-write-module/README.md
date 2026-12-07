# Terraform: write the module everyone keeps copy-pasting

**Budget:** ~25m  ·  **Needs:** terraform, Python 3
**Module:** [08 Terraform](../../README.md)  ·  **Lesson:** [f08](../../../00-fundamentals/f08-terraform-mental-model/)

## The ask

From the platform team's planning doc:

> Every app's rendered config is a hand-copied block of HCL, and three of them have drifted.
> Write a reusable module: one call per app, inputs validated at plan time so a typo fails
> in the PR and not in production, and the root module drives it from a single map so
> adding an app is one line.

Nothing is broken here: this is a **writing** drill. Interviewers ask for exactly this
("write a module with variables, validation, for_each and outputs") with a blank editor and
a clock. Only the `local` provider is used, so it runs offline with no cloud credentials.

## The spec

### Module `modules/app_config`

Inputs (in `modules/app_config/variables.tf`), each with a type and a description:

| Input | Type | Default | Valid values |
| --- | --- | --- | --- |
| `name` | string | (required) | matches `^[a-z][a-z0-9-]{1,30}$` |
| `environment` | string | (required) | exactly `dev`, `staging` or `prod` |
| `replicas` | number | `2` | a whole number from 1 to 10 |
| `port` | number | `8080` | a whole number from 1024 to 65535 |
| `labels` | map(string) | `{}` | anything |

Every rule in the last column is enforced with a `validation` block, so a bad value fails
`terraform plan` with "Invalid value for variable".

One resource: a `local_file` at `out/<environment>/<name>.json` **relative to the root
module** (use `path.root`), with `file_permission = "0644"`, whose content is the JSON
encoding of:

```
{
  name        = <name>
  environment = <environment>
  replicas    = <replicas>
  port        = <port>
  labels      = <labels, plus app = <name> and env = <environment>>
}
```

`app` and `env` always win over anything the caller passes in `labels` with the same key.

Outputs (in `modules/app_config/outputs.tf`):

- `config_path`: the rendered file's path.
- `url`: `http://<name>.<environment>.svc.cluster.local:<port>`.

### Root module (`main.tf`)

- `var.apps` is already written: a map of app name to settings, with `optional()` defaults.
  Leave its type and default as they are.
- Call the module **once per entry in `var.apps`, with `for_each`**, so each app is addressed
  by its name (`module.app["checkout"]`). Removing one app must never touch another.
- Output `app_urls`: a map of app name to that app's `url`.

## Setup

```bash
./setup.sh      # clears state and out/, runs terraform init
terraform validate && terraform plan
```

## Grading

```bash
./verify.sh
```

Works on a copy of your files (your own state is never touched) and checks: init, validate
and plan pass; the plan renders exactly one file per app at the right path with the right
content; `app_urls` is right; apply works and a second plan is empty; removing one app
deletes only that app's file; eleven out-of-spec inputs (bad names, environments, replica
counts including `2.5`, ports) are each rejected by validation; and in-spec edge values still
plan.

Keep notes in `MY-NOTES.md`. Be ready to say out loud: `count` vs `for_each` and what goes
wrong when you remove the middle item of a `count` list; what `optional()` does; and how you
would version and publish this module for other teams.

## Rules

- **No AI assistance.**
- Restate the spec before you type. Get one app planning cleanly, then add validation.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
