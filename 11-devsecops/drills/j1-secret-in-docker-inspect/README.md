# Secrets: the password every developer can read

**Budget:** ~35m  ·  **Needs:** Docker + Compose
**Module:** [11 DevSecOps](../../README.md)  ·  **Lesson:** [f04](../../../00-fundamentals/f04-containers/)

## Symptom

From the security team, 10:40:

> During the access review we found that anyone in the `docker` group on the ledger host can read
> the ledger database password. One of the contractors pasted it into a ticket to show us. We
> need that closed before the review signs off. The password itself is being rotated separately
> next week; for now, keep the same value but make sure nobody with Docker access can read it.

ledger-sync must keep working while you do this.

## Setup

```bash
./setup.sh
```

A Docker Compose project (`drill-j1`): the `db` Postgres container and the `sync` service built
from `app/`. Fix it however you would in real life: edit the files, then `docker compose up -d
--build`.

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

Keep notes in `MY-NOTES.md` as you go. That file is reviewed for *reasoning* -
`verify.sh` only grades the fix.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can say, in one sentence, every place the password was
readable and why.

## Cleanup

```bash
./teardown.sh
```
