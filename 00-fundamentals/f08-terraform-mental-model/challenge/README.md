# f08 challenge: a refactor that would recreate everything

**Type:** break/fix. **Time:** 30-45 minutes. **Needs:** Terraform 1.9+ and network access to
the Terraform registry for the `hashicorp/local` and `hashicorp/random` providers. No cloud
account; everything is local files and local state.

## The ticket

> **PLAT-874** · Refactor PR #212 is blocked
>
> PR #212 changes our service resources from `count` to `for_each` (keyed by service name)
> and renames the database password resource. CI posted the plan and it wants to destroy and
> recreate **every** service resource and the password. That can't merge: the instance
> suffixes are in other teams' dashboards and alerts, and a new password means a database
> outage.
>
> Security also flagged the PR: the new `db_password` output prints the password in plain
> text in every CI log. The deploy job is being switched to read the password from the
> secret manager, so it doesn't need that output.
>
> Please make the PR mergeable: keep the refactor, but the plan must not destroy or create
> anything, and the password must not be printed.

## Setup

```bash
./setup.sh
terraform -chdir=work plan
```

`setup.sh` applies the old configuration (`starter/before/`) in `work/` so you have real
state, then replaces `work/main.tf` with the PR's version (`starter/after/`). You work in
`work/`.

## Done when

- `terraform plan` in `work/` shows **no resource to destroy and none to create**.
- The resources stay keyed by service name (`random_id.suffix["api"]` and so on).
- The instance suffixes are still the ones that existed before the refactor.
- No output shows the database password in plain text.
- `./verify.sh` prints PASS.

## Rules

- Don't run `terraform apply` until the plan is clean. If you apply too early, the suffixes
  change and the only way back is `./teardown.sh && ./setup.sh`.
- Express the fix in configuration, so that CI (which runs `plan` against the shared state)
  sees the same clean plan. Editing the state file by hand is not a fix.
- Don't edit `starter/`, `.suffixes-at-setup.json` or `verify.sh`.
- In `MY-NOTES.md`, answer: after your fix, where does the password still live in plain
  text, and who can read it?

## Clean up

```bash
./teardown.sh
```
