# Linux: the export worker never finishes

**Budget:** ~25m  ·  **Needs:** Docker
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f01](../../f01-shell-linux/)  ·  **Index:** [drills](../README.md)

## Symptom

From the data team, 09:10:

> The inventory export hasn't landed since the platform migration on Friday. The
> export-worker container is Up, it isn't restarting, CPU is flat at zero, and its log
> says "export started" and then nothing, ever. No error, no stack trace. Inventory is
> definitely up: the storefront reads from it all day. We restarted the worker twice;
> it starts, says "export started" again, and sits there. Is it deadlocked?

**Requirements:** the export finishes with every item, and keeps finishing on its own
schedule. Making it fail faster is not finishing.

## Setup

```bash
./setup.sh
```

Two containers on the Docker network `e6-net`: `e6-worker` (the export worker) and
`e6-inventory` (the service it reads from). The worker's config is
`work/export.conf`, mounted at `/etc/export/` in the worker. The images are slim: no
`ps`, `ss` or `strace` inside. the drill host has them, and you need `sudo` there.

## Your job

Find out what the worker is waiting for, prove it, fix the cause, then:

```bash
./verify.sh
```

Write in `MY-NOTES.md` what the worker was blocked in (the syscall), on which file
descriptor, and what was on the other end of it.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can explain why the worker never got an error, and
what would have to be true of the other end for a connection to succeed but never answer.

## Cleanup

```bash
./teardown.sh
```
