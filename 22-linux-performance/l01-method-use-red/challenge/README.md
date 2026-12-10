# l01 challenge: box-7 is slow, and the host says it's fine

**Type:** investigation, graded by answer file. **Time:** 30-45 minutes per incident.
**Needs:** Docker, `python3`, and on the host `sysstat` (`pidstat`, `mpstat`) and `procps`.
No root needed: everything you have to read is readable by your user.

## The ticket

> **OPS-3120** · Priority: medium
>
> The `api` on box-7 has been misbehaving since about ten minutes after the last
> restart. Check its log. Infra looked at the host: CPU around 6-7%, more than half the
> memory free, disks quiet. They closed it as "not infrastructure" and sent it to you.
>
> box-7 is a slot, not a whole machine: the `api` and five background workers
> (`indexer`, `thumbnailer`, `reportgen`, `cachewarm`, `mailer`) share 1 CPU, 256 MB of
> memory and 80 processes. Find out what is actually wrong, which process is causing it,
> and the evidence, before anyone restarts anything.

## Setup

```bash
./setup.sh
docker logs --tail 20 m22-l01     # the api's own view
docker top m22-l01                # its processes, as host PIDs
```

The slot is the Docker container `m22-l01`. Its processes are ordinary host processes, so
`ps`, `pidstat` and `/proc/<pid>` work on them from the host, and its cgroup lives under
`/sys/fs/cgroup` (find the path with `cat /proc/<pid>/cgroup`). It stops itself after an
hour.

Each `./setup.sh` starts a **new incident, picked at random** (the fault and the culprit
can both change). When you've passed one, run it again.

## Contract: `work/answer.json`

```json
{
  "resource": "cpu | memory | disk | network | pids",
  "culprit": "the name of the process responsible, as ps shows it (comm)",
  "evidence": "the name of the cgroup interface file of the slot that proves the resource is saturated, e.g. memory.events"
}
```

## Done when

`./verify.sh` prints PASS for the incident that is running.

## Rules

- No AI assistance. The lesson and the man pages are your references.
- Before you write an answer, fill in the USE table in `MY-NOTES.md` for **every** row,
  host and slot, with the command you used and the value you saw. "Unknown" is allowed;
  blank is not.
- Don't read `box/box.py` or `work/box/`. They are the incident, not the investigation.
- Don't restart or change the container. The evidence goes with it.

## Clean up

```bash
./teardown.sh
```
