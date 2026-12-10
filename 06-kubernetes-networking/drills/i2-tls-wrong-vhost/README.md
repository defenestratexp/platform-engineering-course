# TLS: the wrong site answers for a name nobody configured

**Budget:** ~30m  ·  **Needs:** see Setup
**Module:** [06 Kubernetes networking](../../README.md)  ·  **Lesson:** [f02](../../../00-fundamentals/f02-networking/)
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
gets reviewed for _reasoning_, which `verify.sh` cannot judge.

## Rules

- **No AI assistance.** Use docs, `--help`, `man` and `kubectl explain`.
- Narrate out loud. These are scored on reasoning, not just the fix.

## Done when

`verify.sh` prints PASS **and** you can state the cause out loud in one sentence.

---

<details>
<summary>Authoring notes: planned drill, not built yet (contains spoilers)</summary>

No `default_server`, so unmatched SNI falls to whichever server block loaded first and serves real content under the wrong certificate. Renaming the file changes the answer, which is the proof. Fixed with `default_server` plus `ssl_reject_handshake`.

</details>
