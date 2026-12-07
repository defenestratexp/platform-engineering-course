# Terraform: the database password is in the build log

**Budget:** ~25m  ·  **Needs:** terraform
**Module:** [08 Terraform](../../README.md)  ·  **Lesson:** [f08](../../../00-fundamentals/f08-terraform-mental-model/)

## Symptom

From the security team, 16:12, with a screenshot of a Jenkins console:

> The payments database password is in plain text in the console log of every payments
> infra build, which about 200 people can read. It's been like that since at least
> PLAT-1987. We are rotating the password tonight; before we do, the pipeline has to stop
> printing it, or the new one leaks on the first run.

**Requirements:** nothing the pipeline logs (`terraform plan`, `apply`, `output`) shows the
password. The deploy job keeps working: `terraform output -raw db_url` still returns the
full connection string, and the app still finds `DATABASE_URL=...` in `out/db.env`. That
file is on a shared host; only its owner should be able to read it.

## Setup

```bash
./setup.sh
```

Local providers only (`hashicorp/local`, `hashicorp/random`); no cloud account.
`verify.sh` replays the pipeline on a clean copy of the `*.tf` files and searches
everything it printed.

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

`verify.sh` prints PASS **and** you can name every place the password was exposed, and the
one place it still is.

## Cleanup

```bash
./teardown.sh
```
