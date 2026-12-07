# l04 challenge: split the monolith

**Type:** build to a contract (state surgery). **Time:** 60-90 minutes. **Needs:**
Terraform 1.9+, `jq`, `od`, and network access to the Terraform registry for
`hashicorp/random` and `hashicorp/local`. No cloud account: every backend here is a local
file.

## The ticket

> **PLAT-1302** · Give the network its own state
>
> `monolith/` manages the shared network *and* the app that runs on it, in one state. Every
> app deploy refreshes the network, every network change needs the app team's review, and
> both teams have write access to everything. Split it:
>
> - `network/` owns the network: `random_id.network`, `terraform_data.vpc` and
>   `terraform_data.subnet[...]`, and publishes `network_name` and `subnet_cidrs` as
>   outputs.
> - `app/` owns the app: `random_pet.app`, `random_password.db`, `terraform_data.app` and
>   `local_file.app_config`. It reads what it needs from the network stack.
>
> These are live: **nothing may be destroyed or recreated**, and when you're done every
> resource is managed by exactly one state.
>
> While you're in there: years ago a script generated the suffix of our legacy bucket, and
> it lives only in `legacy-suffix.txt`. Bring it under the app stack as `random_id.legacy`
> without changing it.

## Setup

```bash
./setup.sh
```

This applies `monolith/` (local state in `work/monolith/terraform.tfstate`), writes the
app's config file to `work/out/app.json`, writes `work/legacy-suffix.txt`, and gives you
`work/network/` and `work/app/`, each with only a `backend.tf` that points at its own
local state file.

## Done when

- `terraform plan` in `work/network` and in `work/app` both say **No changes**
  (`-detailed-exitcode` exits 0).
- `work/network`'s state holds exactly the four network resources, and `work/app`'s state
  holds exactly the four app resources plus `random_id.legacy`, at the same addresses they
  had in the monolith.
- Every resource is the same object it was at setup: same IDs, same suffix, same password,
  same config file.
- `random_id.legacy`'s `hex` is the value in `legacy-suffix.txt`.
- The monolith's state holds no resources, and whatever is left of its configuration would
  not create anything.
- `./verify.sh` prints PASS.

## Rules

- No AI assistance.
- Don't edit any state file by hand (no text editor, no `jq` writing to a `.tfstate`). Use
  configuration (`removed`, `import`, `moved`) and Terraform's own commands
  (`terraform state ...`).
- Back up each state before you change it (`terraform state pull > backup.tfstate`). If you
  break something, `./teardown.sh && ./setup.sh` starts again.
- Not every resource can be imported (`local_file` can't). `random_id` can: read its docs
  for the import ID format, which is not the hex.
- Don't edit `.ids-at-setup.json`, `legacy-suffix.txt` or `verify.sh`.
- Answer the questions in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh
```
