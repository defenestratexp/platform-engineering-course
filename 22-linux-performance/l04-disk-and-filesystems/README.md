# l04 Disk and filesystems: IOPS, latency, queues, fsync, and "full" that isn't

By the end you can read `iostat -x` without being misled by `%util`, relate IOPS,
throughput, latency and queue depth to each other, explain why an fsync-heavy workload is
slow on a disk that looks idle, find which process is doing the I/O, and recognise the two
kinds of "No space left on device" that `df -h` doesn't explain: inode exhaustion and
deleted files that are still open.

## Why it matters on a platform team

Storage problems arrive disguised. A database's p99 doubles and the CPU graphs are flat. A
node goes `DiskPressure` and evicts pods, though `du` on every directory adds up to half the
disk. A logging agent stops shipping with `ENOSPC` on a filesystem at 40%. In the cloud,
disks are network devices with performance that depends on their size and type, so "the disk
is slow" is often "the disk is exactly as fast as what we bought". The platform team picks
the storage classes, the node boot disks and the log rotation, and has to explain all of it.

The [e7 drill](../../00-fundamentals/drills/e7-disk-full-du-disagrees/) practises the
deleted-but-open file on its own, and [04 l04](../../04-containers/l04-debugging-and-runtime-security/)
shows it inside a container. This lesson puts both "full" cases next to the performance side.

## Concepts

### Four numbers for a disk

- **IOPS**: I/O operations completed per second (`r/s` + `w/s` in `iostat`).
- **Throughput**: bytes per second (`rkB/s` + `wkB/s`).
- **Latency**: time per I/O, from the moment the block layer queued it to completion
  (`r_await`, `w_await`, in milliseconds). This includes time waiting in the queue.
- **Queue depth**: how many I/Os are in flight at once (`aqu-sz`, the average queue size).

They're tied together by Little's law: **in-flight = arrival rate x time in system**. A
device doing 2,000 IOPS at 4 ms each has about 8 I/Os in flight on average. If latency
rises while IOPS stays flat, the queue is growing: the device is saturated, or something
underneath it (a cloud volume's provisioned limit) is.

IOPS and throughput trade off through I/O size: 1,000 IOPS of 4 KiB reads is 4 MiB/s;
1,000 IOPS of 1 MiB reads is 1 GiB/s. A volume limited to 3,000 IOPS and 140 MiB/s hits the
IOPS cap with small random I/O and the throughput cap with large sequential I/O. Know which
one you're at.

### Reading `iostat -x`

```bash
iostat -xz 1        # extended stats, skip idle devices, every second (ignore the first report)
```

| Column | Meaning | Watch for |
|---|---|---|
| `r/s`, `w/s` | reads and writes completed per second | compare to the device's IOPS limit |
| `rkB/s`, `wkB/s` | throughput | compare to its throughput limit |
| `rareq-sz`, `wareq-sz` | average I/O size (KiB) | small = random, large = sequential |
| `r_await`, `w_await` | average latency per I/O including queueing (ms) | the number users feel; SSD reads under 1 ms, network disks a few ms |
| `aqu-sz` | average queue length | sustained above ~1 per device "lane" = waiting |
| `%util` | share of time the device had at least one I/O in flight | **misleading** on SSDs, NVMe, RAID and cloud volumes |

`%util` was meaningful when a disk served one request at a time: 100% busy meant full. A
modern SSD or a cloud volume serves dozens in parallel, so it can show 100% `%util` with
plenty of capacity left. Judge saturation by **latency and queue length** against what the
device should do, not by `%util`. A cloud volume that has hit its provisioned IOPS shows
exactly that: flat IOPS at a round number, rising `await`, growing `aqu-sz`.

`/proc/pressure/io` (and `io.pressure` in a cgroup) gives the stall view: the share of time
tasks waited on I/O.

### Who is doing the I/O

```bash
pidstat -d 1            # kB_rd/s, kB_wr/s and iodelay per process
cat /proc/<pid>/io      # cumulative: rchar/wchar (all reads/writes, cache included),
                        # read_bytes/write_bytes (what actually went to the block device)
```

`rchar` vs `read_bytes` is a quick cache hit check: a process that reads 2 GB (`rchar`)
with 20 MB of `read_bytes` is served from page cache. `iodelay` in `pidstat -d` is time the
process spent blocked waiting for block I/O, in clock ticks: the off-CPU time (l01) that
belongs to the disk.

Note that writes are attributed when the kernel's writeback flushes them, and a container's
I/O is charged to its cgroup (`io.stat` in the cgroup directory has per-device bytes and
operations).

### The page cache, writeback and fsync

A normal `write()` copies data into the page cache and returns: no disk I/O yet. The kernel
writes dirty pages back later (after about 30 seconds by default, or sooner when dirty memory
passes a threshold; heavy writers are then throttled in `write()` itself). That's why writes
look fast and why a crash can lose the last seconds of them.

`fsync(fd)` (and `fdatasync`, `O_SYNC`, `O_DSYNC`) waits until the file's data, and for
`fsync` its metadata, is on stable storage, including a cache flush on the device. That's
how databases, message queues and consensus systems (etcd) make a write durable, and it's
expensive: each fsync is at least one device round trip, typically 0.05-1 ms on a local SSD
and 1-5 ms or more on a network volume, regardless of how few bytes were written.

So an fsync-heavy workload is limited by **fsync latency**, not by bandwidth:

- A program that fsyncs every 100-byte record can't exceed about 1 / fsync latency records
  per second per thread: ~500/s on a 2 ms volume, while `iostat` shows a few hundred kB/s and
  the team says the disk "is barely used".
- The fix is batching (group commit: many records per fsync), not a bigger disk. A faster
  disk (lower latency) helps; a disk with more throughput doesn't.
- etcd is the classic case on Kubernetes: its write-ahead log fsyncs on every commit, so
  slow disk fsync shows up as slow API server writes and leader elections. Its
  `etcd_disk_wal_fsync_duration_seconds` histogram exists for exactly this.

### "No space left on device", when there is space

`ENOSPC` means the filesystem couldn't allocate what it needed. That's not always blocks.

**Inodes.** Every file and directory uses an inode. Many filesystems (ext4, tmpfs with
`nr_inodes`) have a fixed number set when they're created. Millions of tiny files (cache
entries, session files, a queue that stores one file per message, a mail spool) can use
every inode while the blocks are mostly free:

```bash
df -h /var/spool        # 40% used
df -i /var/spool        # IUse% 100%: no new files, whatever df -h says
```

Find where they are by counting files, not bytes:
`find /var/spool -xdev -type f | cut -d/ -f1-4 | sort | uniq -c | sort -rn | head`.
XFS and btrfs allocate inodes dynamically and rarely hit this; ext4 does.

**Deleted but open.** A file's blocks are freed when its last link is removed **and** the
last open file descriptor to it is closed. Delete a log file that a process still has open,
and the name disappears (`du` no longer counts it) while the blocks stay allocated (`df`
does). The process keeps writing into a file nobody can see.

```bash
lsof +L1                              # open files with link count 0 (deleted), on the host
ls -l /proc/<pid>/fd | grep deleted   # one process
```

Fixes, in order of preference: make the process reopen its file (most daemons reopen logs
on `SIGHUP`, or have a "reopen" command; that's what `postrotate` in logrotate is for);
restart it; or, as a stopgap that frees the space but leaves the process writing into a
deleted file, truncate it through `/proc`: `: > /proc/<pid>/fd/<n>`. Logrotate's
`copytruncate` avoids the problem for programs that can't reopen, at the cost of losing
lines written during the copy.

### Disks on Kubernetes and in the cloud

- **Ephemeral storage**: container writable layers, `emptyDir` (disk-backed) and logs live
  on the node's disk. The kubelet tracks `ephemeral-storage` per pod against requests and
  limits, and evicts pods when the node's filesystem or its inodes run low
  (`nodefs.available`, `nodefs.inodesFree`, `imagefs.*` eviction signals). "DiskPressure" can
  be inodes.
- **Persistent disks are network devices** with limits that scale with size and type. On
  GCP, `pd-balanced` and `pd-ssd` IOPS and throughput grow with provisioned size (and with the
  VM's vCPU count, which caps a VM's total disk performance); Hyperdisk lets you provision
  IOPS and throughput separately. A 10 GB volume for a database is a performance decision,
  usually a bad one.
- **Local SSDs** are fast and low-latency but tied to the node: their data is lost when the
  node goes. Good for caches and scratch, not for the only copy.

## Try it

The cost of fsync, on your own disk, in a scratch directory (writes a few hundred KB):

```bash
d=$(mktemp -d)
python3 - "$d" <<'PY'
import os, sys, time
path = os.path.join(sys.argv[1], "wal")
rec = b"x" * 100
for label, every in [("fsync every record", 1), ("fsync every 100 records", 100)]:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC)
    t = time.monotonic()
    for i in range(1, 2001):
        os.write(fd, rec)
        if i % every == 0:
            os.fsync(fd)
    os.close(fd)
    s = time.monotonic() - t
    print(f"{label:26s} {2000 / s:10.0f} records/s")
PY
rm -rf "$d"
```

The same bytes, one to three orders of magnitude apart. Run `iostat -xz 1` in another
terminal during the first case: few kB/s, many small writes, the disk "barely used".

Inodes run out before space does (a tmpfs capped at 200 inodes, inside a throwaway
container):

```bash
docker run --rm --tmpfs /t:size=64m,nr_inodes=200 python:3.12-alpine sh -c '
  i=0; while touch /t/f$i 2>/dev/null; do i=$((i+1)); done
  echo "created $i files"; touch /t/one-more; df -h /t; df -i /t'
```

`touch: /t/one-more: No space left on device`, with `df -h` at 0% and `df -i` at 100%.

Who is doing I/O on your machine right now:

```bash
iostat -xz 1 3
pidstat -d 1 3
cat /proc/pressure/io
```

## Common mistakes

- **Reading `%util` as capacity** on SSDs and cloud volumes. Read `await` and `aqu-sz`.
- **Reading the first `iostat` report**, which is since boot.
- **Buying throughput for a latency problem.** An fsync-per-record workload needs lower
  latency or batching; a bigger, faster-streaming disk changes nothing.
- **Trusting `df -h` alone.** Check `df -i` too.
- **Deleting a big log file to free space** while the writer has it open. Nothing is freed,
  and the writer now logs into the void.
- **`rm -rf` on a spool or queue directory to make room**, without fixing why it grew. It
  fills again, and you've lost whatever was in it.
- **Tiny persistent volumes for databases** in the cloud, where size buys performance.

## AWS ↔ GCP

| Concern | GCP | AWS |
|---|---|---|
| Block volumes | Persistent Disk (`pd-standard`, `pd-balanced`, `pd-ssd`): performance scales with size; Hyperdisk: provision IOPS and throughput separately | EBS `gp3` (baseline 3,000 IOPS / 125 MiB/s, provision more), `io2` (provisioned IOPS) |
| Volume metrics | Cloud Monitoring `compute.googleapis.com/instance/disk/*` (ops, bytes, throttled ops and bytes) | CloudWatch `VolumeReadOps`, `VolumeQueueLength`, `VolumeThroughputPercentage` |
| Node-local fast disk | Local SSD (NVMe), ephemeral; GKE ephemeral storage on local SSD | Instance store NVMe |
| Kubernetes storage classes | `standard-rwo` (pd-balanced), `premium-rwo` (pd-ssd), Hyperdisk classes | `gp3` via the EBS CSI driver |

## Check yourself

1. A volume shows 3,000 IOPS flat for an hour, `w_await` rising from 2 ms to 30 ms, and
   `aqu-sz` growing. What's going on?
2. An NVMe disk shows `%util` 100%. Is it saturated? What do you look at instead?
3. A service writes 50 KB/s and is limited to 400 writes per second, at which point it
   stalls. The disk is a network volume. What is the likely mechanism, and the fix?
4. `df -h` shows 35% used, and every new file fails with `No space left on device`. Name two
   causes and the command that tells them apart.
5. You `rm` a 20 GB log file and `df` doesn't change. Why, and what are your options without
   restarting the process?
6. Why can a pod be evicted for disk pressure on a node where `df -h /` shows 60% used?

<details>
<summary>Answers</summary>

1. The volume is at its provisioned IOPS limit: completions can't go above 3,000/s, so extra
   work queues, and latency is mostly queueing. Reduce IOPS (batching, caching, bigger I/Os)
   or provision more (bigger disk, higher tier, Hyperdisk with more IOPS).
2. Not necessarily: `%util` only means at least one I/O was in flight all the time, and NVMe
   serves many in parallel. Look at `r_await`/`w_await` against what the device should do,
   and at `aqu-sz`, plus `io.pressure` / `/proc/pressure/io`.
3. A synchronous write (fsync or O_DSYNC) per record: each costs one volume round trip
   (~2.5 ms here), so 400/s per writer. Batch several records per fsync (group commit), or
   move to lower-latency storage. More throughput doesn't help.
4. Inodes exhausted (`df -i` shows 100%), or the space is reserved/filled in ways `df -h`
   doesn't show to you (reserved blocks for root on ext4, a quota). `df -i` distinguishes the
   first; for deleted-but-open files `df` would show the space as used.
5. A process still has the file open: the blocks are freed only when the last descriptor is
   closed. Make the process reopen its log (SIGHUP or its reopen command), or truncate the
   open file through `/proc/<pid>/fd/<n>` to free the blocks now (the process keeps writing
   into a deleted file).
6. The kubelet also evicts on inodes (`nodefs.inodesFree`) and on the image filesystem
   (`imagefs`), and uses its own thresholds; or the 60% is a different filesystem from the
   one holding container layers and `emptyDir` volumes.

</details>

## The challenge

[challenge/README.md](challenge/README.md): an ingest box (a container with two small tmpfs
filesystems, so nothing touches a real disk) rejects every record with `No space left on
device` while `df -h` shows room. Fix it live, without restarting the box or the ingest
process, so it accepts cleanly and stays that way.

## Further reading

- *Systems Performance*, 2nd ed. (Brendan Gregg): ch 8 (file systems: page cache, write-back,
  synchronous writes, inodes), ch 9 (disks: IOPS, throughput, latency, queueing, `iostat`
  and its `%util` caveat, `pidstat -d`), ch 11 (storage in the cloud and in containers).
- Kernel docs: [Block layer statistics](https://docs.kernel.org/block/stat.html) (what
  `iostat` reads), [PSI](https://docs.kernel.org/accounting/psi.html),
  [Control Group v2: IO](https://docs.kernel.org/admin-guide/cgroup-v2.html#io).
- Man pages: `iostat(1)`, `pidstat(1)`, `fsync(2)`, `lsof(8)`, `logrotate(8)` (`postrotate`,
  `copytruncate`), `proc_pid_io(5)`.
- GCP: [Persistent Disk performance](https://cloud.google.com/compute/docs/disks/performance),
  [Hyperdisk](https://cloud.google.com/compute/docs/disks/hyperdisks).
- Kubernetes: [Node-pressure eviction](https://kubernetes.io/docs/concepts/scheduling-eviction/node-pressure-eviction/),
  [Local ephemeral storage](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/#local-ephemeral-storage).
- etcd: [Hardware recommendations: disks](https://etcd.io/docs/v3.5/op-guide/hardware/#disks).
