# Terraform: adding one item to a list breaks the plan

**Budget:** ~30m  ·  **Needs:** terraform
**Module:** [08 Terraform](../../README.md)  ·  **Lesson:** [f08](../../../00-fundamentals/f08-terraform-mental-model/)

## Symptom

Ticket PLAT-2304, from a developer on the refunds team:

> I added `refunds` to the `services` list, which is the whole onboarding process
> according to the README, and now `terraform plan` fails with `Invalid for_each
> argument`. The error message itself suggests running `-target` first, and someone on
> the platform team says that's what they always do. Is that really the process? We
> also need this config for the new EU environment next month.

**Requirements:** refunds gets its `out/refunds-<suffix>.conf`. The three files that are
already live (`billing`, `ledger`, `payouts`) keep their exact names and are never
replaced: running services read them. Onboarding the next service, or standing up a
brand-new environment, must not need `-target`.

## Setup

```bash
./setup.sh
```

Local providers only (`hashicorp/local`, `hashicorp/random`); no cloud account.

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

Keep notes in `MY-NOTES.md` as you go. That file is reviewed for *reasoning* —
`verify.sh` only grades the fix.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can state the cause in one sentence.

## Cleanup

```bash
./teardown.sh
```
