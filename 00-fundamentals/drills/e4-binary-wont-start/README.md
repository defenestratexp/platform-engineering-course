# Linux: the vendor binary won't start

**Budget:** ~25m  ·  **Needs:** Docker, gcc
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f01](../../f01-shell-linux/)  ·  **Index:** [drills](../README.md)

## Symptom

From the finance-ops channel, 07:40:

> The 02:10 reconcile on ledger-01 didn't produce a report again. Cron mailed root "exit
> 127". The vendor sent us invctl 2.1 last week, we unpacked it to /opt/invctl like their
> notes say, and the file is right there, it's executable, `ls -l` shows it. The vendor
> says "works on our build box" and wants us to reinstall the server from their image.
> We are not reinstalling a production box for a CLI. Can you make it run?

**Requirements:** the nightly job (`/usr/local/bin/nightly-reconcile`, run by cron as
root with an empty environment) prints the 2.1 reconcile report. Same box: no rebuilding
the container, no new OS image.

## Setup

```bash
./setup.sh
docker exec -it e4-ledger-host bash     # you are now on ledger-01
```

The box is a `debian:12-slim` container. It has `ldd` and `ldconfig`, but not binutils;
the drill host has `readelf` and `objdump`, and `docker cp` works both ways.

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

`verify.sh` runs the job the way cron does (`env -i`), so a variable exported in your
shell does not count. It also reads `MY-NOTES.md`: paste the `ldd` and `readelf` output
that proved the cause.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can say, what the
loader was looking for, where it looked, and why your first idea for a fix would or
would not have worked.

## Cleanup

```bash
./teardown.sh
```
