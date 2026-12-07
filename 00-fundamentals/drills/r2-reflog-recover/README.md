# Git: my commits are gone

**Budget:** ~20m  ·  **Needs:** git, Python 3
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f03](../../f03-git/)  ·  **Index:** [drills](../README.md)

## Symptom

A message to yourself, yesterday, 18:40:

> Three commits of token-refresh work on main, not pushed yet. Mei pushed /version, so I
> "synced" with origin, wrote a runbook note, tried a cache idea on a branch and threw it
> away. Now `git log` shows no auth work at all. `git status` is clean. The PR was due
> today.

## Setup

```bash
./setup.sh
cd work/ledger-api
```

`work/origin.git` is the remote.

## Your job

Get the three auth commits back onto `main` and pushed to `origin`, keeping Mei's
`/version` commit and your runbook commit. Keep them as three commits. The cache spike
stays thrown away.

```bash
./verify.sh
```

`verify.sh` reads `origin`'s main. It matches commits by content (patch-id), so
cherry-pick, rebase and merge all count.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can say how long git keeps what you just recovered,
what would have made it unrecoverable, and how you'd find a lost commit if the reflog
itself were gone.

## Cleanup

```bash
./teardown.sh
```
