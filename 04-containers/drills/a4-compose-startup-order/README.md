# Compose: api crashes on first start, fine on retry

**Budget:** ~25m  ·  **Needs:** see Setup
**Module:** [04 Containers](../../README.md)  ·  **Lesson:** [f04](../../../00-fundamentals/f04-containers/)
**Status:** 📋 planned. Only the spec exists; `setup.sh` and `verify.sh` exit 2 (not runnable) until it is built.

## Symptom

> _TO AUTHOR: this section states the SYMPTOM ONLY, written as an alert or a user
> report. It must not name the cause, the component at fault, or the fix._

## Setup

```bash
./setup.sh      # builds the broken environment
```

## Your job

Diagnose and fix it. Then:

```bash
./verify.sh     # objective PASS/FAIL - this is the grade, not your own judgement
```

Write what you found in `MY-NOTES.md` as you go. That file is yours; it is what
gets reviewed for *reasoning*, which `verify.sh` cannot judge.

## Rules

- **No AI assistance.** Use docs, `--help`, `man` and `kubectl explain`.
- Narrate out loud. These are scored on reasoning, not just the fix.

## Done when

`verify.sh` prints PASS **and** you can state the cause out loud in one sentence.

---

<details>
<summary>Authoring notes: planned drill, not built yet (contains spoilers)</summary>

`depends_on` waits for *started*, not *ready*; the compose fix is a healthcheck plus `condition: service_healthy`. The complete answer has both halves: the compose fix, and client retry with backoff, because Kubernetes has no `depends_on` and the database can die at 3am anyway.

</details>
