# Git: what happened in payments last week

**Budget:** ~30m  ·  **Needs:** git, Python 3
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f03](../../f03-git/)  ·  **Index:** [drills](../README.md)

## The ask

From the Head of Engineering, Monday:

> Payments had a rough week. Before the retro I want numbers, not impressions: how much
> changed, who changed it, where the churn was, and how much of it was the duplicate-charge
> ticket. Don't build a dashboard. Just tell me.

This is the interview question "how would you analyse hundreds of commits a week?",
answered against a real history. Use git's own tools.

## Setup

```bash
./setup.sh
cd work/payments
```

## Questions

"Last week" means **from Monday 2026-11-16 00:00 UTC up to, not including, Saturday
2026-11-21 00:00 UTC**, by commit date, for commits reachable from `main`. Be exact about
the window: git's date parsing has opinions of its own.

| Key | Question |
| --- | --- |
| `commits` | How many commits landed last week, merges included? |
| `merges` | How many of those are merge commits? |
| `top-author` | Who authored the most non-merge commits last week? One person, by name. |
| `top-author-commits` | How many non-merge commits did that person author last week? |
| `most-commits-file` | Which file was touched by the most non-merge commits last week? Path from the repo root. |
| `most-churn-file` | Which file had the most lines changed (added + deleted) in non-merge commits last week? |
| `pay-4127` | How many commits last week mention `PAY-4127` anywhere in their message? |

Answers go in `answers.txt`, one per key. Record the command behind each one in
`MY-NOTES.md`.

```bash
./verify.sh
```

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can explain each place where an obvious first command
gives a different number from the right one.

## Cleanup

```bash
./teardown.sh
```
