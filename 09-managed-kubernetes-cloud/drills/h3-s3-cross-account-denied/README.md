# S3: cross-account read denied, and the bucket policy allows it

**Budget:** ~40m  ·  **Needs:** ☁ AWS account (talk-through until built)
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

Reasoning drill. Three independent causes: the KMS key policy, object ownership under ObjectWriter, and the reader having no KMS permission in its own account. Includes the bucket-owner-cannot-read-its-own-object diagnostic.

</details>
