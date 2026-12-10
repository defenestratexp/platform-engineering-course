# l04 challenge: ingest-2 says the disk is full, and it isn't

**Type:** break/fix, live. **Time:** 30-45 minutes. **Needs:** Docker, `python3`. Nothing
here writes to a real disk: the box's filesystems are small tmpfs mounts inside the
container `m22-l04`.

## The ticket

> **INGEST-57** · Priority: critical
>
> ingest-2 has rejected every record since 03:00. Status says `No space left on device`.
> On-call ran `df -h` on the box: `/spool` is under 40% used. They were about to restart the
> box when the incident lead stopped them: ingest holds the last few minutes of records in
> memory and a restart loses them.
>
> Runbook notes for ingest-2:
>
> - `ingest` writes each record to `/spool/incoming/` and an audit line to
>   `/var/log/app/ingest.log`. A record is only accepted if both succeed. Like most daemons,
>   it reopens its log on `SIGHUP`.
> - `shipper` moves records to `/spool/sent/` and keeps some there for replay. Its config is
>   `/etc/shipper/shipper.conf` (re-read continuously). Replay needs at least the last 200
>   shipped records.
> - A nightly log rotation job runs at 03:00.

## Setup

```bash
./setup.sh
docker exec m22-l04 cat /run/ingest/status
docker exec -it m22-l04 sh        # df, ls, lsof, ps, python3 are available
```

The shipper's config is `work/conf/shipper.conf` on your machine, mounted into the box at
`/etc/shipper/`. Edit either side.

## Done when

`./verify.sh` prints PASS. It watches the box for 30 seconds and requires:

- the box and the `ingest` process were never restarted;
- `ingest` accepted records at its normal rate (about 100 a second) with **no** errors;
- `/spool` stayed below 70% of its inodes the whole time, with at least 200 shipped records
  kept in `/spool/sent`;
- `ingest` writes to a log file that exists on `/var/log/app`, which is less than half full,
  and holds no deleted file open.

## Rules

- No AI assistance.
- Don't restart the container or kill `ingest`. Don't edit `lab/` or `verify.sh`.
- Fix causes, not just symptoms. Freeing space that fills again in a minute is not a fix,
  and `verify.sh` will notice.
- Write in `MY-NOTES.md`, for each filesystem, the command that showed it was full and the
  number `df -h` showed at the same moment.

## Clean up

```bash
./teardown.sh
```
