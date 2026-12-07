# l03 challenge: a plan gate for the pipeline

**Type:** build to a contract. **Time:** 60-90 minutes. **Needs:** Terraform 1.9+, `jq`, and
network access to the Terraform registry for `hashicorp/random`. Write the gate in bash + jq
or in Go (build it to `work/plan-gate`). No cloud account.

## The ticket

> **PLAT-1240** · Gate applies on what the plan actually does
>
> Last quarter a PR that "only renamed a label" replaced a protected resource, and the
> reviewer approved a 400-line plan without reaching the `-/+`. We want a check in the
> pipeline, between `plan -out` and `apply`, that reads the saved plan's JSON and blocks
> what humans miss:
>
> - nothing marked protected may be deleted or replaced, whatever the reason;
> - some resource types may never be replaced;
> - a plan with more than N changes needs a human to split it or sign off.
>
> It must print every change it saw with the reason Terraform gave, so the job log is
> readable on its own, and exit non-zero when the plan breaks a rule.

## Setup

```bash
./setup.sh
```

This creates:

- `work/plan-gate`: a stub that exits 2. Replace it with your gate.
- `work/policy.json`: an example policy.
- `work/sandbox/`: a small configuration (`hashicorp/random` and `terraform_data` only),
  already applied with `base.tfvars`, for making real plans to test against. Change
  variables, use `-replace`, `-destroy` or `terraform taint`, and look at what
  `terraform show -json` produces for each.

## The contract

### Invocation

```
work/plan-gate POLICY_JSON PLAN_JSON
```

`PLAN_JSON` is the output of `terraform show -json PLANFILE`. `POLICY_JSON` looks like:

```json
{ "max_changes": 5, "no_replace_types": ["random_password"] }
```

### What counts as a change

Look at every entry of `resource_changes` whose `mode` is `"managed"` (ignore data
sources). Map its `change.actions` to one word:

| `change.actions` | Action |
|---|---|
| `["create"]` | `create` |
| `["update"]` | `update` |
| `["delete"]` | `delete` |
| `["delete","create"]` or `["create","delete"]` | `replace` |
| `["forget"]` | `forget` |
| `["no-op"]`, `["read"]` | not a change (this includes a pure move) |

### Rules

A resource is **protected** when its prior values (`change.before`) have
`keepers.protected == "true"` (the `random_*` resources) or `input.labels.protected ==
"true"` (`terraform_data`). These stand in for a label like `protected=true` on a real
cloud resource.

| Rule | Violation when |
|---|---|
| `DELETE_PROTECTED` | a protected resource is deleted or replaced |
| `REPLACE_FORBIDDEN` | a resource whose `type` is in `no_replace_types` is replaced |
| `TOO_MANY_CHANGES` | the number of changes is greater than `max_changes` |

One resource can break more than one rule.

### Output (stdout), exactly

1. One line per change, sorted by address in byte order:
   `CHANGE <action> <address>`, followed by ` <reason>` when the plan gives an
   `action_reason` for it (for example `replace_because_cannot_update`,
   `replace_by_request`, `replace_because_tainted`, `delete_because_each_key`).
2. One line per violation, all violation lines sorted in byte order:
   `VIOLATION DELETE_PROTECTED <address>`, `VIOLATION REPLACE_FORBIDDEN <address>`,
   `VIOLATION TOO_MANY_CHANGES <changes>/<max_changes>`.
3. A last line: `RESULT: PASS changes=<n>` when there are no violations, otherwise
   `RESULT: FAIL violations=<v>`.

Example:

```
CHANGE delete terraform_data.item["network"] delete_because_each_key
CHANGE delete terraform_data.item["queue"] delete_because_each_key
VIOLATION DELETE_PROTECTED terraform_data.item["network"]
RESULT: FAIL violations=1
```

Diagnostics go to stderr; `verify.sh` ignores stderr.

### Exit codes

| Code | Meaning |
|---|---|
| `0` | no violations |
| `1` | one or more violations |
| `2` | can't do the job: wrong number of arguments, a file that can't be read or isn't JSON, a policy without `max_changes` and `no_replace_types`, or a JSON document that isn't a plan (a plan has both `format_version` and `planned_values`; `terraform show -json` without a plan file gives you the *state*, which doesn't) |

A gate that can't read its input must never exit `0`.

## Done when

`./verify.sh` prints PASS. It applies the sandbox configuration in a temporary directory,
builds a dozen real plans (routine changes, deletes, replacements for several reasons,
too many changes, a destroy plan), runs your gate on each with two policies, and compares
stdout and the exit code. Then it feeds it bad input.

## Rules

- No AI assistance. The plan JSON is documented: read the "JSON Output Format" page, then
  look at real output with `jq`.
- Work from the JSON, not from the human-readable plan text.
- Don't edit `fixtures/` or `verify.sh`.
- Answer the questions in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # deletes work/, including your gate: copy it out first if you want it
```
