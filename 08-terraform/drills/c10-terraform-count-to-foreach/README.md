# Terraform: onboard ledger-staging without rotating everyone's password

**Budget:** ~25m  ·  **Needs:** terraform, Python 3
**Module:** [08 Terraform](../../README.md)  ·  **Lesson:** [f08](../../../00-fundamentals/f08-terraform-mental-model/)

## The ask

Ticket PLAT-2291, "Drive namespaces from the team registry":

> Namespaces are a hand-maintained `count` list, and the last time someone inserted an entry
> in the middle, Terraform regenerated the database password of every namespace after it.
> The team registry (`teams.tf`) is merged; make it the source of truth. First consumer:
> ledger wants a `staging` environment. The five live namespaces must keep their passwords.
> CI runs the plan against production state and blocks any destroy, and nobody gets to run
> `terraform state mv` against production by hand.

This is a **writing** drill: you are rewriting `main.tf`, not hunting a fault. Only the
`random` provider and the built-in `terraform_data` are used, so it runs offline.

## The spec

- Remove `var.namespaces`. Every namespace now comes from `var.teams` (in `teams.tf`; leave
  that file as it is): one namespace per team per environment, named `<team>-<env>`. That is
  the five live ones plus `ledger-staging`.
- Keep the resource names `random_password.db` and `terraform_data.namespace`, with the
  same password arguments, but key both with **`for_each`** on the namespace name:
  `random_password.db["payments-prod"]`, not `[1]`.
- Each `terraform_data.namespace` instance's `input` is an object with exactly these
  attributes: `name` (`<team>-<env>`), `team`, `env`, `owner` (the team's owner) and `cpu`
  (that environment's `cpu`).
- Add an output `namespace_owners`: a map of namespace name to its team's owner.
- The plan against the current state must destroy **nothing** and create only
  `ledger-staging`'s two resources. The five live passwords stay exactly as they are.
- **Don't** apply, and don't touch the state (`state mv`, `state rm`, `import`). CI runs the
  plan against the real state, so the refactor has to be expressed in the code.

## Setup

```bash
./setup.sh      # applies the count-based config; state holds the five live namespaces
terraform plan
```

## Grading

```bash
./verify.sh
```

Checks that the state file is exactly what `setup.sh` left, then plans and checks that:
nothing is destroyed or replaced; only `ledger-staging` is created; both resources are keyed
by namespace name, one instance per team environment; the five live passwords are unchanged;
each `input` and the `namespace_owners` output match the spec. If you changed the state,
re-run `./setup.sh` (your `*.tf` edits are kept).

Keep notes in `MY-NOTES.md`. Be ready to say out loud: why `count` re-keys everything after
an insertion; why `flatten` is needed to `for_each` over a nested map, and what the map key
must be; `moved` blocks vs `terraform state mv`, and when you can delete the `moved` blocks.

## Rules

- **No AI assistance.**
- Read the plan before you change anything, and say out loud what it will do.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
