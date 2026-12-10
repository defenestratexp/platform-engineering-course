# l03 Memory: page cache, working set, pressure and the OOM killer

By the end you can say what a container's memory number is actually made of (anonymous
memory, page cache, shared memory, kernel memory), which parts the kernel can take back and
which it can't, read memory pressure from PSI and `memory.events`, tell a leak from a cache
that is growing as designed, and explain why Kubernetes says `OOMKilled` about a process
whose heap was small.

## Why it matters on a platform team

Memory is the resource that kills instead of slowing down. A CPU limit costs latency; a
memory limit ends the process with `SIGKILL`, mid-request, with nothing in the application
log. The questions that land on the platform team are always the same: "our heap is 40 MB,
why are we OOMKilled at 128?", "the node has 6 GB free, why was my pod evicted?", "memory
grows forever, is it a leak?". You answer them from kernel counters, not from the
application's opinion of itself.

[04 l01](../../04-containers/l01-container-internals/) shows where `memory.max` and
`memory.events` live and how an OOM kill plays out in a container; the
[e9 drill](../../00-fundamentals/drills/e9-k8s-oomkilled-evidence/) practises proving
OOMKilled vs evicted. This lesson is about what fills the cgroup and how to read it.

## Concepts

### Virtual, resident, and what the kernel can take back

A process asks for memory with `malloc` (which uses `brk` or `mmap`). That reserves
**virtual address space** and nothing else: no RAM is used until the process **touches** a
page, at which point a page fault maps a physical page in. So:

- **VSZ** (virtual size) counts everything reserved. Mostly meaningless for pressure.
- **RSS** (resident set size) counts pages currently in RAM for this process, including
  shared library pages that other processes also map.
- **PSS** (proportional set size) splits each shared page among the processes that share it.
  Sum PSS over processes and you get a number that adds up; sum RSS and you count shared
  pages several times. `smem`, or `/proc/<pid>/smaps_rollup`, gives PSS.

Linux overcommits by default: `malloc` almost always succeeds, because most reserved memory
is never touched. The bill arrives later, when pages are touched and there's no RAM left:
then the kernel has to **reclaim** something or kill something.

What it can reclaim depends on the kind of page:

| Kind | Examples | Reclaimable? |
|---|---|---|
| **Anonymous** (`anon`) | heap, stacks, `mmap(MAP_ANONYMOUS)` | only by writing to **swap**. With no swap (the Kubernetes default), never |
| **File-backed, clean** (`file`, `inactive_file`) | page cache of files read, mapped binaries and libraries | yes, cheaply: drop it, re-read from disk later |
| **File-backed, dirty** (`file_dirty`, `file_writeback`) | file data written but not yet on disk | after writeback; heavy writers get throttled |
| **Shared memory** (`shmem`) | **tmpfs** (including `emptyDir: {medium: Memory}` and `/dev/shm`), `memfd`, SysV shm | **only to swap**. It counts as file pages in `memory.stat`, but behaves like anon |
| **Kernel** (`slab`, `sock`, `kernel_stack`, `pagetables`) | dentry and inode caches, socket buffers | partly (`slab_reclaimable`) |

That table is the whole of this lesson in one place. If a cgroup's usage is mostly
reclaimable file cache, it's fine. If it's anon or shmem approaching the limit, it's about to
be killed.

### "Free" memory and the page cache

`free -m` on a healthy server shows `free` near zero and a large `buff/cache`. That's the
kernel using spare RAM to cache files, which it gives back the moment something needs it.
The number to read is **`available`**: an estimate of how much could be allocated without
swapping, which counts reclaimable cache. A host with 200 MB free and 9 GB available is fine;
one with 200 MB free and 300 MB available is in trouble.

The same is true inside a cgroup. `memory.current` **includes** page cache charged to the
group. A container that reads a 2 GB file will show `memory.current` near its limit and is
not in danger: the kernel reclaims the cache when the group hits `memory.max`.

### Working set: the number Kubernetes acts on

The kubelet (and `kubectl top`, and GKE's dashboards) report a container's **working set**:

```
working_set = memory.current - inactive_file
```

It's an estimate of memory that can't be dropped easily: anon, shmem, active page cache.
It's the number the kubelet compares against eviction thresholds and the one that best
predicts an OOM kill. Two consequences:

- A container that only reads files sees its working set bounce as `active_file` grows and
  shrinks; it's not a leak.
- **tmpfs counts fully.** Pages in a memory-backed `emptyDir` are `shmem`: in the working set,
  charged to the container, unreclaimable without swap. A pod that writes 100 MB of scratch
  files to `medium: Memory` uses 100 MB of its memory limit, whatever its heap profiler says.
  (Since Kubernetes 1.32 the tmpfs is sized to the pod's memory limit by default, which
  doesn't change who pays for its pages.)

### The OOM killer, globally and per cgroup

When an allocation can't be satisfied even after reclaim:

- **In a cgroup at `memory.max`**: the kernel runs reclaim within the group (dropping its
  page cache, writing back dirty pages, swapping if allowed). If that fails, the cgroup OOM
  killer picks a victim **inside the group** (the largest by its badness score, adjusted by
  `oom_score_adj`) and sends `SIGKILL`. `memory.events` increments `max` (the limit was hit),
  `oom` and `oom_kill`. The container runtime reports the container as `OOMKilled`; the exit
  code is 137 (128 + 9).
- **On the whole node**: the global OOM killer can pick any process on the machine. The
  kubelet sets `oom_score_adj` by QoS class (BestEffort pods first, Guaranteed last) to steer
  it, and tries to **evict** pods before it gets there.

Eviction is different from an OOM kill: the kubelet sees a node signal
(`memory.available` below its threshold, or disk pressure), picks pods by QoS and usage
above request, and terminates them gracefully. The pod's status says `Evicted` with a
message naming the resource. If a ticket says "evicted" but the container's last state says
`OOMKilled` with exit 137, it was the container's own limit, not the node.

`memory.high` is a softer limit: above it the kernel throttles the group's allocations and
reclaims aggressively, but doesn't kill. Kubernetes uses it for the `MemoryQoS` feature;
it's useful to know when you see `high` counting up in `memory.events`.

### Pressure: before the kill

Kills are the error signal. The saturation signals come first, and they matter because a
group that spends its time reclaiming is slow long before it's dead:

- **PSI**: `memory.pressure` in the cgroup (or `/proc/pressure/memory`). `some` is time when
  at least one task stalled on memory (reclaim, refaulting evicted pages back, swap-in);
  `full` is time when all of them did. A group with `full avg10` in double digits is
  thrashing.
- **`memory.events` `high` and `max`**: how often the group hit those limits. `max` climbing
  with `oom_kill` flat means the kernel is still managing to reclaim, just.
- **`memory.stat` `workingset_refault_file`**: cache pages that were evicted and needed again
  soon after. High refaults mean the cache is too small for the working set: the group is
  re-reading the same files from disk.
- **Major page faults** (`pidstat -r`, `majflt/s`): faults that needed disk I/O. A process
  with many is paging in its own code or data.

### Swap

A small amount of swap lets the kernel move cold anonymous pages out and keep hot cache in.
No swap turns the "slow" phase into "dead". Kubernetes historically required swap off; since
1.34, `NodeSwap` is GA for cgroup v2 nodes with `LimitedSwap` for Burstable pods. Most GKE
node pools still run without swap. Know which your nodes do before you read a memory graph.

### Leak, or growth?

A process whose RSS climbs and never falls is not necessarily leaking:

- Allocators (glibc malloc, jemalloc, Go's runtime) keep freed memory for reuse and return it
  to the OS lazily or not at all. RSS ratchets up to the high-water mark and stays.
- Caches warm up. An in-process cache with no size bound grows until the data set fits.
- Garbage-collected runtimes size the heap relative to live data (Go's `GOGC`, the JVM's
  `-Xmx`). The JVM in particular reserves up to `-Xmx` and uses it; give it a limit it can see
  (`-XX:MaxRAMPercentage`) and leave headroom for off-heap memory.

The test that separates them: **does it level off under steady load?** A leak grows with
the number of requests served, forever. Growth levels off. Plot RSS (or working set) against
requests served, not against time.

## Try it

Page cache is charged to the group, and reclaimed when needed. This container has a 64 MB
limit and reads 200 MB of data (generated, written to a file in the container, then read
back twice):

```bash
docker run --rm --memory 64m --memory-swap 64m python:3.12-alpine sh -c '
  head -c 200000000 /dev/urandom > /tmp/data; cat /tmp/data > /dev/null; cat /tmp/data > /dev/null
  grep -E "^(anon|file|shmem) " /sys/fs/cgroup/memory.stat
  cat /sys/fs/cgroup/memory.current /sys/fs/cgroup/memory.max
  grep -E "max|oom_kill" /sys/fs/cgroup/memory.events'
```

It survives: `memory.current` sits near the limit, mostly `file`, and `oom_kill` is 0. The
kernel kept dropping cache. (`/tmp` here is the container's writable layer, a real disk.)

Now put 40 MB in tmpfs instead, and then ask for 40 MB of heap in the same 64 MB group:

```bash
docker run --rm --memory 64m --memory-swap 64m --tmpfs /scratch:size=256m python:3.12-alpine sh -c '
  head -c 40000000 /dev/urandom > /scratch/data
  grep -E "^(anon|file|shmem) " /sys/fs/cgroup/memory.stat
  python3 -c "b = bytearray(40 * 2**20); print(\"allocated 40 MB\")"; echo "python exited $?"
  grep oom_kill /sys/fs/cgroup/memory.events'
```

`shmem` is about 40 MB (and is also counted inside `file`), and python is killed with 137
before it prints anything: 40 MB of heap plus 40 MB of tmpfs doesn't fit in 64 MB, and the
tmpfs pages had nowhere to go. The `size=256m` on the mount didn't help: the mount's size
limit and the cgroup's memory limit are separate checks, and the cgroup ran out first.

Read a live process's memory honestly, on your own machine:

```bash
pid=$(pgrep -n -u "$USER" bash)
grep -E '^(Rss|Pss|Pss_Anon|Pss_File|Pss_Shmem|Swap):' /proc/$pid/smaps_rollup
pidstat -r 1 3          # minflt/s, majflt/s, RSS per process
free -m                 # read "available"
cat /proc/pressure/memory
```

## Common mistakes

- **Reading `free` instead of `available`**, and "fixing" a healthy machine.
- **Trusting the application's heap number** while tmpfs, page cache or native allocations
  fill the cgroup. The cgroup is what gets killed.
- **Memory-backed `emptyDir` for scratch data** because RAM is fast, under a memory limit
  sized for the heap.
- **Calling an OOM kill an eviction** (or the reverse). Read the container's
  `lastState.terminated.reason` and the pod's `status.reason`.
- **Requests far below usage.** A Burstable pod using well over its memory request is first
  in line when the node runs short, however small its limit.
- **Raising the limit as the first fix**, without knowing what fills it. Sometimes right;
  often it just moves the kill to the node.
- **Summing RSS** across processes or containers that share libraries or memory, and
  getting more memory used than the machine has.

## AWS ↔ GCP

| Concern | GCP | AWS |
|---|---|---|
| Container memory metrics | GKE: `kubernetes.io/container/memory/used_bytes` split by `memory_type` (`evictable`, `non-evictable`); working set in cAdvisor metrics | Container Insights: `container_memory_working_set`; cAdvisor metrics in Managed Prometheus |
| Node memory pressure and eviction | kubelet eviction thresholds set by GKE per machine size; node conditions in Cloud Logging | EKS: kubelet `evictionHard` in the node bootstrap configuration |
| Pay-per-request memory | Autopilot bills requests; pods that exceed them are OOM-killed or evicted | Fargate: the task's memory size is a hard cap |
| Swap | Off on most GKE node images | Off on EKS AMIs by default |

## Check yourself

1. A container's `memory.current` is 95% of `memory.max` and has been for hours. Is it about
   to be OOM-killed? What do you read to find out?
2. Why does a memory-backed `emptyDir` count against the container's memory limit, and why
   can't the kernel reclaim it?
3. `kubectl describe pod` shows `Last State: Terminated, Reason: OOMKilled, Exit Code: 137`.
   The team says "the node evicted us". Who's right, and what would eviction have looked like?
4. A Go service's RSS grows from 200 MB to 900 MB over a day and then stays flat. Leak? What
   would you plot to be sure?
5. Which `memory.stat` and `memory.events` counters tell you a group is thrashing before it's
   killed?
6. What does `working_set = memory.current - inactive_file` leave in, and why does the
   kubelet use it rather than `memory.current`?

<details>
<summary>Answers</summary>

1. Not necessarily: if most of it is page cache (`file`, especially `inactive_file`), the
   kernel will reclaim it when needed. Read `memory.stat` (`anon`, `shmem`, `file`,
   `inactive_file`), `memory.events` (`max`, `oom_kill`) and `memory.pressure`.
2. Its pages are tmpfs pages (`shmem`), charged to the cgroup of the process that wrote them.
   There is no file on disk to drop them back to, so the only place to reclaim them to is
   swap; with no swap, they're as fixed as heap.
3. The container's own limit: `OOMKilled` and 137 come from the cgroup OOM killer.
   Eviction would show the pod (not the container) with `Status: Failed`,
   `Reason: Evicted`, a message naming the node resource that was low, and the kubelet's
   eviction event.
4. Probably not: leveling off points to the runtime's heap sizing, a cache warming up, or the
   allocator keeping freed memory. Plot working set (or live heap) against requests served
   (or items cached) under steady load. A leak keeps growing with work done.
5. `memory.pressure` (`some` and `full` avg10), `memory.events` `high` and `max` climbing,
   `memory.stat` `workingset_refault_file` (and `pgmajfault`) rising.
6. It leaves in anon, shmem and active page cache: memory that is hard or impossible to
   reclaim quickly. `memory.current` also counts inactive cache the kernel would drop at
   once, which would make every file-reading pod look about to die.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a nightly report Job is OOMKilled every run,
though its heap is a fraction of its limit and the limit can't be raised. Find what is
filling the cgroup, prove it from `memory.stat`, and get the report through with the full
amount of work and the platform's 128Mi ceiling intact.

## Further reading

- *Systems Performance*, 2nd ed. (Brendan Gregg): ch 7 (memory: paging, overcommit, page
  cache, reclaim and the OOM killer, RSS vs PSS, PSI, leak vs growth), ch 11 (memory limits
  in containers, page cache charged to the cgroup).
- Kernel docs: [Control Group v2: Memory](https://docs.kernel.org/admin-guide/cgroup-v2.html#memory)
  (`memory.stat` fields, `memory.events`, `memory.high`),
  [tmpfs](https://docs.kernel.org/filesystems/tmpfs.html).
- Kubernetes: [Node-pressure eviction](https://kubernetes.io/docs/concepts/scheduling-eviction/node-pressure-eviction/),
  [emptyDir](https://kubernetes.io/docs/concepts/storage/volumes/#emptydir),
  [Swap memory management](https://kubernetes.io/docs/concepts/cluster-administration/swap-memory-management/).
- GKE: [Container memory metrics](https://cloud.google.com/monitoring/api/metrics_kubernetes).
- Man pages: `proc_pid_smaps(5)` (`smaps_rollup`), `free(1)`, `pidstat(1)`.
