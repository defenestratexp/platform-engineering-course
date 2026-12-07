# Compose: connection refused between services

**Budget:** ~20m  ·  **Needs:** Docker + Compose
**Module:** [04 Containers](../../README.md)  ·  **Lesson:** [f04](../../../00-fundamentals/f04-containers/)

## Symptom

Ticket from the on-call channel, 02:14:

> orders-api has been failing health checks since the deploy. The logs say it
> can't reach the database — looks like connection refused. Database container
> is up and I can psql into it fine from my laptop. Did someone change the
> postgres port?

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
