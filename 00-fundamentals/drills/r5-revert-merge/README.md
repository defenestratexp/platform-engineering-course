# Git: pull batch-send out of main, now

**Budget:** ~20m  ·  **Needs:** git, Python 3
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f03](../../f03-git/)  ·  **Index:** [drills](../README.md)

## Symptom

From the on-call channel, 16:05:

> Since this morning's deploy the notifier opens a new SMTP connection per message and the
> relay is rate-limiting us. It's the batch-send PR (#212). Back it out of main so the next
> deploy is clean. Keep Priya's welcome-email typo fix and the changelog that landed after
> it. main is protected: no force-push, and four other people have already pulled.

## Setup

```bash
./setup.sh
cd work/notifier
```

`work/origin.git` is the remote, with main protected the way a hosted repo would be.

## Your job

Make `origin`'s main ship the code as if #212 had never merged, keeping everything else,
without rewriting any history that's already on `origin`.

```bash
./verify.sh
```

`verify.sh` compares `origin`'s code (not the changelog) with the expected result, so any
route there passes.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can say what will surprise the team when Sam fixes
batch-send on his branch and merges it again, and what they have to do about it.

## Cleanup

```bash
./teardown.sh
```
