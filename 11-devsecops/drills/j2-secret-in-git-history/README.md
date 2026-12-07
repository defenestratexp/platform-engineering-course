# Git: the key was removed four months ago

**Budget:** ~40m  ·  **Needs:** git, Python 3
**Module:** [11 DevSecOps](../../README.md)  ·  **Lesson:** [f03](../../../00-fundamentals/f03-git/)

## Symptom

Secret-scanning alert, forwarded from the security team:

> **AWS access key detected** in `payments-service`.
> Key ID: `AKIAZDRILL7J2EXAMPLE`.

The developer's reply on the alert, before closing it as a false positive:

> That key was removed four months ago, see "Remove hardcoded credentials". It isn't in the
> code any more. Closing.

Security has reopened it. They want the key gone from the repository for real, and the
exposure dealt with, without losing the project's history or its release tags.

## Setup

```bash
./setup.sh
```

This builds `workspace/payments-service` (the team's clone) and `workspace/origin.git` (a bare
repository standing in for the hosted remote everybody pulls from). Treat `origin.git` as the
hosted copy; you can run commands in it directly to stand in for what you would ask the
hosting provider to do.

The key is fake. Write what you would do about the real one in `ROTATION.md` in this
directory.

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

Keep notes in `MY-NOTES.md` as you go. That file is reviewed for *reasoning* -
`verify.sh` only grades the fix.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can explain, in one sentence each, why the developer's
reply was wrong and why cleaning the history is not enough on its own.

## Cleanup

```bash
./teardown.sh
```
