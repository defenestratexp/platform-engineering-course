# Platform SDK: a policy gate for the Terraform module library

**Budget:** ~1.5h  ·  **Needs:** Python 3
**Module:** [15 Platform engineering](../../README.md)  ·  **Lesson:** [f08](../../../00-fundamentals/f08-terraform-mental-model/)

## The ask

`tf-modules` is a library of AWS modules that client stacks pin by git ref. Several modules
pin the AWS provider only `>= 5.0.0`, so a fresh `init` can pull provider 6.x and break them.
Another ticket fixes the pins, validates, and tags a release. This exercise builds the gate
that keeps it fixed: a checker that runs in CI on every change to the library, so the next
module can't reintroduce the problem.

`./setup.sh` creates the library at `work/tf-modules` (modules under `aws/modules`). Write
`scripts/check-modules.py` (Python 3, standard library) or `scripts/check-modules.sh` in it.
To grade a checker in a different module library, `export TF_MODULES_DIR=...`.

## Input

`check-modules [modules-dir]`, default `aws/modules` (relative to the repo root). Every
immediate subdirectory is a module, except names starting with `.` or `_`. Files are
`terraform fmt`-formatted: top-level blocks start in column 0.

## The rules

| Rule | Line printed | When |
| --- | --- | --- |
| standard files | `<mod>: missing-file:<name>` | any of `README.md main.tf outputs.tf variables.tf versions.tf` is missing |
| Terraform version | `<mod>: required-version-missing` | no `required_version` in a `terraform {}` block |
| provider pins | `<mod>: provider-unbounded:<provider>` | an entry in `required_providers` has no `version`, or a constraint with no upper bound. Bounded means at least one part is `< X`, `<= X`, `~> X`, or an exact version (`5.31.0`, `= 5.31.0`). `>=` and `!=` alone are not bounds |
| no provider blocks | `<mod>: provider-block:<name>` | a top-level `provider "<name>" {` block: the caller configures providers, never the module |
| documented inputs | `<mod>: variable-no-description:<var>` | a `variable` block with no `description` attribute of its own (one inside a nested `type = object({...})` doesn't count) |
| typed inputs | `<mod>: variable-no-type:<var>` | a `variable` block with no `type` |
| documented outputs | `<mod>: output-no-description:<out>` | an `output` block with no `description` |

Comments (`#`, `//`, `/* ... */`) don't count: a commented-out line is not there. Every
`required_providers` entry is the object form (`aws = { source = ..., version = ... }`).

## Output

One line per violation, sorted by byte order. Nothing else on stdout. **Exit 0** when
clean, **1** when there are violations, **2** on a usage error (two arguments, or the
directory doesn't exist).

## Worked example

`./setup.sh` writes `work/modules/` with three modules:

```
iam-role: output-no-description:arn
sqs-queue: provider-unbounded:aws
```

Exit 1.

## Grading

```bash
./verify.sh
```

Nine hidden module libraries (stdout and exit code must match), then your checker runs on
the library's own `aws/modules`: it must finish, print only well-formed lines, and flag `vpc`
while its `versions.tf` still says `>= 5.0.0`. Once the pins are fixed, it should print
nothing.

## Read first

- *Terraform: Up & Running* 3e, ch 4 (modules, module versioning) and ch 8
  (production-grade modules).
- developer.hashicorp.com: "Standard Module Structure", the style guide ("pin modules to a
  specific major and minor version", `required_version`), and "Version Constraints".

## Rules

- **No AI assistance.** List the traps you expect in the fixtures before you run verify.

## Done when

`verify.sh` prints PASS **and** you can answer: why a module must never declare a
`provider` block; why `~> 5.0` and not `>= 5.0`; and how a library of modules gets
released: one tag for the repo or one per module (`vpc/v1.2.0`), and what each costs the
teams pinning `?ref=`.

## Cleanup

```bash
./teardown.sh
```
