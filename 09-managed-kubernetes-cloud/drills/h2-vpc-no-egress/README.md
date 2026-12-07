# VPC: the private subnet that cannot reach anything

**Budget:** ~45m  ·  **Needs:** ☁ AWS account (talk-through until built)
**Module:** [09 Managed Kubernetes and cloud](../../README.md)  ·  **Lesson:** [f09](../../../00-fundamentals/f09-cloud-identity/)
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

A reachability simulator walks each flow through routing, security groups and NACLs in both directions. Five defects; two only appear after another is fixed. The pair worth the most are the same mistake in opposite directions: a stateless NACL needs its own rule for the reply, on the ephemeral port.

</details>
