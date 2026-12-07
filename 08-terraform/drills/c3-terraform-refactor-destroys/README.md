# Terraform: the tidy-up that wants to delete production

**Budget:** ~30m  ·  **Needs:** terraform, Python 3
**Module:** [08 Terraform](../../README.md)  ·  **Lesson:** [f08](../../../00-fundamentals/f08-terraform-mental-model/)

## Symptom

CI comment on PR #412, "Tidy-up: move storage into a module":

> **terraform plan: 2 to add, 0 to change, 2 to destroy** ❌ blocked by policy
> (destroys in production need a change ticket)

The author, in the thread:

> It's a pure refactor! I moved two resources into `modules/storage` with
> identical arguments. Nothing about the bucket or the password changed. Why does
> it want to destroy them? Can I just get an admin to approve the destroy?

The PR is in the working tree. State is production as it stands, from before
the PR.

**Requirements:** the module layout from the PR lands; the bucket and the database
admin password are the same objects they are today; the fix works when CI runs
it, not only on your machine.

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

`verify.sh` prints PASS **and** you can state the cause in one sentence.

## Cleanup

```bash
./teardown.sh
```
