# Terraform: the plan is never clean

**Budget:** ~35m  ·  **Needs:** terraform
**Module:** [08 Terraform](../../README.md)  ·  **Lesson:** [f08](../../../00-fundamentals/f08-terraform-mental-model/)

## Symptom

Slack, #platform, from the release engineer:

> The nightly drift check pages us every single night for the payments host
> config, and nobody has touched it in weeks. I ran `terraform apply` by hand,
> it succeeded, and the very next `terraform plan` wants to change things again.
> Someone tried `lifecycle { ignore_changes = all }` on it last month and the
> page didn't stop. Can we make "apply, then plan" come back clean?

**Requirements** - whatever you change, these must still hold:

- `out/build-manifest.txt` carries a `generated_at` line with an RFC 3339 time.
  Release tooling reads it.
- `out/motd` contains the line `environment: production`. The on-call runbook
  greps the banner for it before running anything destructive.

## Setup

```bash
./setup.sh
```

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

`verify.sh` prints PASS **and** you can state *both* causes in one sentence
each.

## Cleanup

```bash
./teardown.sh
```
