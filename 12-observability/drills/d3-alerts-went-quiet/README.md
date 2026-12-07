# Alerting: a six-hour outage and a silent pager

**Budget:** ~45m  ·  **Needs:** see Setup
**Module:** [12 Observability and incidents](../../README.md)  ·  **Lesson:** [f10](../../../00-fundamentals/f10-troubleshooting-method/)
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

Reasoning drill. A ratio over an absent metric is an empty vector, not zero; `up{job=...}` with a renamed job selects nothing and is indistinguishable from not firing. Covers staleness and the 5m lookback, no-data vs flat zero, and why a dead man's switch must be evaluated outside Prometheus.

</details>
