# Git: where did the 30-cent fee come from, and what's left to port?

**Budget:** ~25m  ·  **Needs:** git, Python 3
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f03](../../f03-git/)  ·  **Index:** [drills](../README.md)

## The ask

From finance engineering:

> Two things before the 3.3 cut. First, `calculate_fee` in `billing/fees.py` adds a fixed
> 30 cents. Who decided that, and which ticket? We need the business reason. Second, the
> `release/3.2` branch got hotfixes after it was cut. Some were ported to main and some
> weren't. How far apart are the two branches, and how many hotfixes still need porting?

## Setup

```bash
./setup.sh
cd work/billing
```

## Questions

| Key | Question |
| --- | --- |
| `fee-commit` | The commit that first added the fixed fee to the fee calculation. |
| `ticket` | The ticket its message cites. |
| `release-only` | How many commits are on `release/3.2` but not on `main`? |
| `main-since-cut` | How many commits are on `main` but not on `release/3.2`? |
| `still-to-port` | How many of the `release-only` commits have **no equivalent change** on `main` yet? |

Answers go in `answers.txt`; the commands behind them in `MY-NOTES.md`.

```bash
./verify.sh
```

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can say what plain `git blame` told you and why, and
the difference between `git diff A..B` and `git diff A...B`.

## Cleanup

```bash
./teardown.sh
```
