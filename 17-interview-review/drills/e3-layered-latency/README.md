# Diagnose 'the site is slow' across four layers

**Budget:** ~45m  ·  **Needs:** see Setup
**Module:** [17 Interview and review](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)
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

nginx → api → postgres, where the api opens a new DB connection per request. Includes a deliberate red herring (a long `proxy_read_timeout` with a comment pointing at it). Graded on method: halving the problem at each layer and stating what each measurement ruled out, not on spotting the answer.

</details>
