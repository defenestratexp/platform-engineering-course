# Terraform: works for everyone who has already run it

**Budget:** ~25m  ·  **Needs:** terraform
**Module:** [08 Terraform](../../README.md)  ·  **Lesson:** [f08](../../../00-fundamentals/f08-terraform-mental-model/)

## Symptom

From the new CI pipeline's first run on `checkout-infra`:

```
│ Error: Read local file data source error
│
│   with data.local_file.endpoint,
│   on main.tf line 33, in data "local_file" "endpoint":
│   33: data "local_file" "endpoint" {
│
│ The file at given path cannot be read.
│
│ +Original Error: open ./generated/endpoint.txt: no such file or directory
```

And in the thread:

> Weird - it plans and applies fine for me, and for Sam. We've both been running
> this for months. Is the CI runner missing something? Maybe just commit
> `generated/` so the runner has the file?

This directory is set up the way it looks on the laptop of someone who has run
it before.

**Requirements:** a fresh checkout must apply first time with no manual steps, and
`generated/app.yaml` must still carry the discovered payments endpoint.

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
