# l02 challenge: three copies of the same stack

**Type:** build to a contract (a refactor of live state). **Time:** 45-75 minutes.
**Needs:** Terraform 1.9+, `jq`, and network access to the Terraform registry for
`hashicorp/random` and `hashicorp/local`. No cloud account.

## The ticket

> **PLAT-1187** · Stop copy-pasting service stacks
>
> `main.tf` holds one hand-written stack per team: a random name suffix, a service record
> and a config file the deploy tool reads. Three teams so far, and two more are waiting.
> Each new stack is a copy of the last one with edits, and they have already drifted
> (ledger has a longer suffix and an extra label; nobody remembers why until they read the
> code).
>
> Turn the stack into a module with a real interface and call it once per team. This runs
> against live state: the suffixes are part of service names that are in DNS and in other
> teams' alerts, so **nothing may be recreated, and nothing about any stack may change.**
> The plan for the refactor PR must be `0 to add, 0 to change, 0 to destroy`.

## Setup

```bash
./setup.sh
terraform -chdir=work plan     # no changes: this is the state you start from
```

`setup.sh` applies `starter/main.tf` in `work/`, so `work/terraform.tfstate` holds the three
live stacks. You work in `work/`.

## The contract

**Layout.** The module lives in its own directory under `work/modules/` (you choose the
name) and is called from `work/main.tf` with **one** `module` block that uses `for_each`,
keyed by team: `payments`, `search`, `ledger`. Only `random_pet.platform` (shared by every
stack) stays in the root module.

**Module inputs:**

| Variable | Type | Required | Rule |
|---|---|---|---|
| `name` | string | yes | lowercase letters, digits and `-`, starting with a letter (it is the team name) |
| `platform` | string | yes | the shared platform identifier |
| `region` | string | yes | |
| `tier` | string | yes | one of `critical`, `standard`, `batch` |
| `replicas` | number | yes | a whole number from 1 to 10 |
| `suffix_bytes` | number | no, default `4` | |
| `extra_labels` | map of strings | no, default `{}` | added to the standard labels |

Every variable has a `description` and the type above; the rules are enforced with
`validation` blocks. You may add more inputs, but only optional ones (with a default).

**Module outputs**, each with a `description`: `suffix` (the hex suffix), `service_name`
(`<name>-<suffix>`), `config_path` (the config file's path).

**Root.** The `service_names` output keeps its name and its value.

## Done when

- `terraform plan` in `work/` shows only moves: `0 to add, 0 to change, 0 to destroy`.
- Every stack keeps its suffix and its service record (same IDs as before).
- The module's interface behaves as the tables say. `verify.sh` calls a copy of your module
  from a scratch configuration with missing, wrongly typed and invalid inputs, and expects
  each to be rejected by Terraform's type check or your validation.
- `./verify.sh` prints PASS.

You don't have to apply, but you can: once the plan is clean, `terraform apply` records the
moves in state, and the plan stays clean afterwards. If you apply too early and something
is recreated, the only way back is `./teardown.sh && ./setup.sh`.

## Rules

- No AI assistance.
- Express the refactor in configuration. `terraform state mv` would work on this one state
  file, but the next environment would need it done again by hand.
- No `provider` blocks inside the module.
- Don't edit `starter/`, `.ids-at-setup.json` or `verify.sh`.
- Answer the questions in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh
```
