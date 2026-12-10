# Terraform: every pipeline run fails to get the state lock

**Budget:** ~20m  ·  **Needs:** Docker, terraform, curl
**Module:** [08 Terraform](../../README.md)  ·  **Lesson:** [f08](../../../00-fundamentals/f08-terraform-mental-model/)

## Symptom

\#platform, 08:55:

> Every payments pipeline run since about 3am fails at `terraform plan` with
> `Error acquiring the state lock`. Nothing is running: I checked Jenkins and there are
> no payments builds in progress. Release 4.13.0 is blocked behind it. The quickest
> suggestion so far is to add `-lock=false` to the pipeline until someone has time to
> look properly. Can you look properly?

**Requirements:** the payments state keeps its locking, and keeps what's in it. The
pipeline will run plain `terraform plan` and `terraform apply`, with no extra flags.

## Setup

```bash
./setup.sh
```

The backend is S3 with S3-native locking (`use_lockfile`). The "S3" is a local SeaweedFS
container on `127.0.0.1:18333` that setup starts (first run pulls a ~200 MB image), so no
AWS account is needed. Treat it as the real bucket.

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
