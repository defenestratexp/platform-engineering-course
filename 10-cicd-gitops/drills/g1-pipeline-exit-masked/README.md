# CI: the pipeline is green and the tests are failing

**Budget:** ~30m  ·  **Needs:** see Setup
**Module:** [10 CI/CD and GitOps](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## Symptom

From the #ledger channel, 08:50:

> Yesterday's build of ledger-sync was green and deployed, but if you open the log, a unit test
> failed right there in the output. Then this morning staging was broken by a migration that,
> again, failed in the log while the build stayed green. How many of our green builds are
> actually green? Please make the pipeline tell the truth.

## Setup

```bash
./setup.sh
```

This copies the pipeline into `workspace/`. `workspace/pipeline.sh` is the file the CI runner
executes; its exit status is the build result. The stage scripts in `workspace/scripts/` are
stand-ins you can make fail on demand:

```bash
cd workspace
TESTS_FAIL=1 ./pipeline.sh; echo "exit=$?"
MIGRATION_FAILS=1 ./pipeline.sh; echo "exit=$?"
LINT_FAILS=1 ./pipeline.sh; echo "exit=$?"
```

Fix `pipeline.sh`. The stand-ins are not the problem, and `verify.sh` uses fresh copies of them.

## Your job

Fix it, then:

```bash
./verify.sh
```

Keep notes in `MY-NOTES.md` as you go. That file is reviewed for *reasoning* -
`verify.sh` only grades the fix.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can explain why `set -e` did not stop any of them.

## Cleanup

```bash
./teardown.sh
```
