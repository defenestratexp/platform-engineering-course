# GitHub Actions: review this workflow before it ships

**Budget:** ~40m  ·  **Needs:** Python 3
**Module:** [10 CI/CD and GitOps](../../README.md)  ·  **Lesson:** [f06](../../../00-fundamentals/f06-data-formats/)

## Symptom

A pull request is open that replaces the team's CI with `repo/.github/workflows/ci.yml`. The
author's description:

> New CI. Runs the tests on every PR (including PRs from forks, so outside contributors get
> feedback), and deploys main to production. Integration tests pull fixtures from S3, so the
> test job needs AWS too. Posts to Slack on deploy. Can someone approve? I want it in today.

The security team left one comment on the PR: **"Blocked. Five separate problems, and any one
of them is enough to block it."** Nothing else.

Find all five and fix the workflow so it can merge, while keeping what it is for: tests on pull
requests, and deploys to production on push to `main`.

## Setup

```bash
./setup.sh
```

This puts the workflow under review in `repo/.github/workflows/ci.yml`. There is no GitHub
here: edit the file (or split it into several) the way you would before approving it. If you
need a real value from the outside world, such as an action's commit SHA, look it up as you
would at work.

## Your job

Fix it, then:

```bash
./verify.sh
```

Keep notes in `MY-NOTES.md` as you go, one line per problem: what it is and what an attacker
does with it. That file is reviewed for *reasoning*; `verify.sh` only grades the result.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.
- Do not read `verify.sh` or `check_workflows.py` first: the checker names what it looks for.

## Done when

`verify.sh` prints PASS **and** you can name the most dangerous of the five and say exactly
who could exploit it.

## Cleanup

```bash
./teardown.sh
```
