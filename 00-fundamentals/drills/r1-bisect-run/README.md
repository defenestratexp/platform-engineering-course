# Git: totals are off by a cent

**Budget:** ~30m  ·  **Needs:** git, Python 3
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f03](../../f03-git/)  ·  **Index:** [drills](../README.md)

## Symptom

From the payments channel, 10:15:

> Finance reconciled November and cart totals are off by a cent on a few hundred orders,
> always low, always on prices ending in a half cent. 1.8 was fine; we've shipped about
> 190 commits since. Sam just added a regression test at the tip (`tests/test_pricing.py`)
> and it fails. Nobody remembers touching rounding. Which commit did this?
>
> Heads up: somewhere in the middle of that range the reports refactor left the package
> unable to build for a while. You can't test pricing at those commits at all.

## Setup

```bash
./setup.sh
cd work/shopcart
```

Known good: tag `v1.8`. Known bad: `main`. `./build.sh` is the CI build step.

## Your job

Find the first bad commit **with `git bisect run`**, not by stepping through by hand.

1. Write `bisect-test.sh` in this drill directory (next to this README): the script
   `git bisect run` calls at each commit it checks out. It runs with the repo as its
   working directory.
2. Run the bisect, read the result, check it makes sense (`git show`), then
   `git bisect reset`.
3. Put the first bad commit's hash in `answers.txt`.

```bash
./verify.sh
```

`verify.sh` checks the hash, then runs its own `git bisect run` with your script in a
throwaway clone. Your script has to reach the same commit unaided, and has to give the
right answer at a commit that doesn't build.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can say, without notes: how many steps bisect needs
for 190 commits and why, what each exit code means to `bisect run`, and what goes wrong if
the test lives inside the repo.

## Cleanup

```bash
./teardown.sh
```
