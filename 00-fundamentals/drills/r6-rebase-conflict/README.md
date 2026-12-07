# Git: bring your branch up to date

**Budget:** ~25m  ·  **Needs:** git, Python 3
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f03](../../f03-git/)  ·  **Index:** [drills](../README.md)

## The ask

From the PR review on `feature/jitter`:

> Looks good, but main has moved: Leo capped the backoff after INC-7031. The repo's rule is
> linear history, so rebase onto main, keep both the cap and your jitter, tests green, then
> I'll approve.

## Setup

```bash
./setup.sh
cd work/rate-limiter     # you are on feature/jitter
```

## Your job

Rebase `feature/jitter` onto `main`. Keep its three commits (one per original change). Both
behaviours have to survive: `backoff(10)` is capped at `max_delay`, and `jitter` still adds
`delay * jitter * rng()`. `python3 -m unittest` passes at the tip. Don't touch `main`.

```bash
./verify.sh
```

Bonus: before you start, turn on `rerere`, abort halfway, start again, and watch what it
does for you.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can say which side is "ours" during a rebase, how you'd
undo a rebase that went wrong after it finished, and when you'd merge instead.

## Cleanup

```bash
./teardown.sh
```
