# Linux: the disk is full, and du says it isn't

**Budget:** ~20m  ·  **Needs:** Docker
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f01](../../f01-shell-linux/)  ·  **Index:** [drills](../README.md)

## Symptom

Pager, 06:02:

> **ingest-01: /data 100% full. Uploads failing (ENOSPC).**

From the on-call before you, in the handover doc:

> df says /data is full. du -sh /data says a few hundred KB. I went through every
> directory with du and found nothing big; the only thing in the spool is last night's
> rotated log and it's tiny. Maybe the filesystem is corrupt? I was going to restart the
> ingest service to see if that clears it, but the uploaders can't take another outage
> this week, so I left it for you.

**Requirements:** uploads work again, with **no restart**: not of the box (the
container), not of the ingest service, not of any of its processes. The event shipper
must keep shipping.

## Setup

```bash
./setup.sh
docker exec -it e7-ingest bash        # you are now on ingest-01
```

The box is a slim container without `lsof`; `/proc` is there, and the drill host has `lsof` and
`sudo`.

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can explain why `df` and `du` disagree, which of them
was telling the truth, and how to keep it from happening at the next rotation.

## Cleanup

```bash
./teardown.sh
```
