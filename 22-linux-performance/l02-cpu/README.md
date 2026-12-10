# l02 CPU: load, run queues, throttling and profiles

By the end you can tell a CPU that is busy from one that is saturated, read the CPU time
split (user, system, iowait, steal) without being fooled by it, explain exactly how a CFS
quota turns 40 ms of work into 400 ms of latency, size a container's CPU request and limit
from that arithmetic, and find the hot code path with `perf` and a flame graph.

## Why it matters on a platform team

CPU limits are the most common self-inflicted latency problem on Kubernetes. Teams copy a
`limits.cpu: 100m` from a template, the service passes its load test on an empty cluster,
and in production its p99 is ten times its average while the node sits mostly idle. The
platform team owns the templates, the LimitRange defaults and the dashboards that would
have shown throttling, so it's the platform team that has to be able to prove it, explain
it, and pick the right numbers.

[05 l02 Resources and QoS](../../05-kubernetes-core/l02-resources-qos/) covers how
requests and limits map to `cpu.weight` and `cpu.max`, and shows throttling in `cpu.stat`.
This lesson is about the latency it causes, how to measure it, and what else can make a
CPU-bound service slow.

## Concepts

### Busy is not the same as saturated

A CPU is **utilized** when it's running something other than the idle task. It is
**saturated** when threads are runnable but have to wait for it. The wait is
**run-queue latency** (also called scheduler latency): time spent ready to run, not
running.

CPUs degrade gracefully compared with disks: the scheduler preempts and time-slices, so a
CPU at 90% usually has short waits. Saturation shows up as:

- `vmstat`'s `r` column (running + runnable tasks) persistently above the number of CPUs;
- `/proc/pressure/cpu` `some` above zero (system-wide, or the cgroup's `cpu.pressure`);
- `pidstat -w`'s **nvcswch/s**, non-voluntary context switches: the scheduler took the CPU
  away from a thread that still wanted it (because its slice ended or someone more deserving
  woke up). **cswch/s**, voluntary switches, are a thread giving up the CPU because it
  blocked (on I/O, a lock, a sleep). A thread with many voluntary switches waits on things;
  one with many non-voluntary switches waits for CPU.
- `/proc/<pid>/schedstat`: three numbers, time on CPU (ns), **time waiting on a run queue
  (ns)**, and number of time slices. Read it twice; the second number's growth is that
  process's run-queue latency.

### Load average, briefly

`uptime` shows three exponentially damped averages (1, 5, 15 minutes) of the number of
tasks that are running, runnable, **or in uninterruptible sleep** (state `D`, usually waiting
for disk or a kernel lock). That third group means a Linux load average is not a CPU
measurement: a host with a hung NFS server can show load 40 with idle CPUs. Use it for one
thing, the trend (1-minute higher than 15-minute: getting worse), and move on.

### Where CPU time goes: the split

`mpstat -P ALL 1` and `vmstat 1` divide each CPU's time:

| Column | Meaning | Read it as |
|---|---|---|
| `us` / `%usr` | user-mode code | your application's own work |
| `sy` / `%sys` | kernel code on behalf of processes | syscalls, page faults, network stack. Above ~30% with no obvious I/O: look at the syscall rate (l05) |
| `%irq`, `%soft` | hard and soft interrupts | packet processing; a single CPU high here means interrupt affinity |
| `wa` / `%iowait` | **idle**, with I/O outstanding | not CPU use. A CPU in iowait is free for any runnable thread. It hints at I/O waiting; it doesn't measure it |
| `st` / `%steal` | the hypervisor ran something else while this vCPU wanted to run | a noisy neighbour or a burstable instance out of credits; you can't fix it from inside the VM |
| `id` | idle | |

Look at the split **per CPU**. Sixteen CPUs averaging 7% can be one CPU at 100%: a
single-threaded process, a lock that serialises everything, or interrupts that all land on
CPU 0. `mpstat -P ALL` shows it; an average never will.

### CFS bandwidth: how a quota becomes latency

The Linux scheduler for normal tasks (CFS, and its successor EEVDF in kernels 6.6+, which
keeps the same bandwidth control) enforces a cgroup's `cpu.max` as **quota per period**.
`limits.cpu: 100m` becomes `10000 100000`: 10 ms of CPU time per 100 ms period, across
**all threads** of the cgroup together.

Walk one request through it. The request needs 40 ms of CPU, and the pod's limit is 100m:

1. 0-10 ms: the request runs and uses the period's 10 ms of quota.
2. 10-100 ms: quota is gone. The thread is runnable but **throttled**: not scheduled until
   the next period, no matter how many idle CPUs the node has.
3. 100-110 ms: another 10 ms of work. Throttled again until 200 ms.
4. ... the fourth slice ends around 310 ms.

40 ms of work, ~310 ms of latency, on an idle node. Under load it gets worse: requests that
arrive while another is running share the same 10 ms per period, so they queue behind each
other and the tail grows into seconds. The average CPU usage of the pod meanwhile looks
modest, because quota-limited usage *can't* go above the limit. The utilization graph is
flat at the limit; the latency graph is the one on fire.

The rules of thumb that follow from this:

- **A limit must fit the burst, not the average.** If one request needs 40 ms of CPU and you
  want it to finish in one period, the limit has to be at least 400m (40 ms per 100 ms),
  more if requests overlap.
- **Threads multiply the burst.** A Go or Java process that sees 16 CPUs starts ~16 worker
  threads. Each can burn CPU in parallel, so a 1-CPU quota is used up in about 6 ms of wall
  time and every thread then waits 94 ms. Set `GOMAXPROCS` (or use a library that reads the
  cgroup quota, as Go 1.25 now does by default) and the JVM's `-XX:ActiveProcessorCount`
  to match the limit.
- **Requests are the guarantee, limits are the ceiling.** `requests.cpu` becomes
  `cpu.weight`: under contention, the CPU is shared in proportion to requests. That protects
  you from noisy neighbours without throttling you when the node is idle. Many platform teams
  set CPU requests carefully and **leave CPU limits off** for latency-sensitive services
  (memory limits stay: memory isn't compressible). Others keep limits for predictability or
  for chargeback. Either way it's a decision to make on purpose, with data.

How to see it, from the cgroup (inside the container, `/sys/fs/cgroup/` is its own):

```
$ cat /sys/fs/cgroup/cpu.stat
usage_usec 81231122
user_usec 80990121
system_usec 241001
nr_periods 9120
nr_throttled 6611
throttled_usec 411923541
```

`nr_throttled / nr_periods` is the share of periods in which the group hit its quota (72%
here), and `throttled_usec` growth per second is how much waiting it caused. On a cluster,
the same numbers come from cAdvisor as `container_cpu_cfs_throttled_periods_total` and
`container_cpu_cfs_periods_total`. Alert on the ratio for latency-sensitive services.

### Who is using the CPU: pidstat

`top` gives you a snapshot. `pidstat` gives you rates per interval, which you can paste
into a ticket:

```bash
pidstat -u 1 5          # %usr, %system, %wait (run-queue wait!) and %CPU per process
pidstat -u -t -p PID 1  # per thread: one hot thread in a pool is a serialisation point
pidstat -w 1 5          # voluntary and non-voluntary context switches per process
```

`%wait` in `pidstat -u` (recent sysstat versions) is the share of time the task was runnable and
waiting for a CPU: run-queue latency per process, for free. Note that `ps` `%CPU` is the
average over the process's whole life, which is almost never the number you want.

### Why is it using the CPU: profiles and flame graphs

Once you know which process is on-CPU, a **sampling profiler** tells you which code. `perf`
interrupts each CPU at a fixed rate (99 times a second is the convention: not 100, so the
samples don't line up with timers firing at round intervals), records the current stack, and
counts identical stacks. It sees user code and kernel code in one stack.

```bash
sudo perf top -p PID                                  # live: hottest functions, now
sudo perf record -F 99 -g -p PID -- sleep 20          # record 20 s of stacks to perf.data
sudo perf report --stdio --no-children | head -40     # text summary
```

A **flame graph** draws those stacks: each box is a function, its width is the share of
samples that included it, and boxes above it are what it called. Read it from the widest
**plateaus at the top** (the functions actually burning CPU) down to the path that led
there. The x-axis is sorted alphabetically, not by time.

```bash
git clone https://github.com/brendangregg/FlameGraph
sudo perf script | ./FlameGraph/stackcollapse-perf.pl | ./FlameGraph/flamegraph.pl > cpu.svg
```

Three things make profiles useless, and all three should be fixed before an incident:

- **Missing frame pointers.** Many distro and container builds omit them, so stacks come out
  one frame deep. Build with `-fno-omit-frame-pointer`, use `--call-graph dwarf`, or rely on
  runtimes that keep them (Go does).
- **Missing symbols**: hex addresses instead of names. JIT runtimes (Java, Node, Python
  3.12+ with `-X perf`) need a perf map file to be readable.
- **Privilege.** `perf` reads kernel events: it needs root, `CAP_PERFMON`, or a relaxed
  `kernel.perf_event_paranoid` (Ubuntu sets it to 4, which blocks unprivileged use
  entirely). On a shared node, that's the right default; plan how on-call gets access.

On Kubernetes, continuous profilers (Google Cloud Profiler, Parca, Pyroscope) do this all
the time at low rates so the profile from the incident window already exists (l06 covers
the eBPF-based ones).

### Other ways CPU becomes latency

- **Steal**: on shared-core or burstable VMs, the hypervisor caps you. `st` climbs, and
  nothing inside the VM shows why.
- **Frequency and power states**: a CPU waking from a deep idle state takes longer to start
  work. Matters for very low-latency services; rarely the first suspect.
- **Lock contention**: threads take turns at one lock; CPU looks moderate, latency is high,
  and voluntary context switches are high. That's off-CPU time (l01), and l06's tools show it.
- **Noisy neighbours without limits**: a pod with no CPU limit and a tiny request can use a
  whole node's idle CPU, and the moment a busy neighbour arrives it's squeezed back to its
  request share. It looked fast in testing because the node was empty.

## Try it

The quota arithmetic, measured. This does 40 ms of CPU work in a container capped at 0.1
CPU:

```bash
docker run --rm --cpus 0.1 python:3.12-alpine python3 -c "
import time
t=time.monotonic(); e=time.thread_time()+0.04
while time.thread_time()<e: pass
print(f'wall {1000*(time.monotonic()-t):.0f} ms for 40 ms of CPU')"
```

Expect about 400 ms. Run it again with `--cpus 0.5` (50 ms of quota per period: usually
one or two periods, 40-70 ms) and with `--cpus 0.25` (25 ms per period: two periods and a
bit, around 165 ms). The work didn't change; the wall time is set by the quota and the
period.

Per-process CPU and context switches with a known load, one busy loop for 10 seconds:

```bash
timeout 10 python3 -c 'while 1: pass' &
pidstat -u 1 3 | grep -E 'Command|python3'      # ~100% usr on one CPU
mpstat -P ALL 1 1 | sort -k4 -n | tail -3       # one CPU near 100%, the average hides it
vmstat -w 1 3                                   # r = 1; us = 100 / number of CPUs
```

Run-queue latency for one process, from `/proc`, no tools needed:

```bash
pid=$(pgrep -n python3); cat /proc/$pid/schedstat; sleep 1; cat /proc/$pid/schedstat
# on_cpu_ns  runqueue_wait_ns  timeslices: the second number barely moves on an idle host
```

If you have root (on a lab VM, not a shared machine), profile it:

```bash
sudo perf record -F 99 -g -p "$(pgrep -n python3)" -- sleep 5
sudo perf report --stdio --no-children | head -30
```

## Common mistakes

- **Reading utilization against the node.** The pod uses "only 0.1 cores" because its limit
  is 0.1 cores. Divide by the limit.
- **Sizing a CPU limit from the average.** Averages say nothing about one request's burst.
  Size to the burst and the overlap at your target load.
- **Scaling out to fix throttling.** More replicas spread the load, but every single
  request still has to fit through its own pod's quota. Latency per request stays high.
- **Ignoring thread count.** A runtime that sizes its thread pool to the host's CPUs burns a
  small quota in a few milliseconds of wall time.
- **Reading `%iowait` as CPU use, or as proof of a disk problem.** It's idle time with I/O
  outstanding. Go to `iostat` (l04).
- **Profiling with no symbols or frame pointers**, then concluding "the time is in
  `[unknown]`".
- **Removing a CPU limit in a namespace with a LimitRange default**: the default puts a limit
  back. Check `kubectl get limitrange`.

## AWS ↔ GCP

| Concern | GCP | AWS |
|---|---|---|
| Throttling metric | GKE: cAdvisor metrics in Managed Service for Prometheus; `kubernetes.io/container/cpu/limit_utilization` | Container Insights; the same cAdvisor counters |
| Continuous profiling | Cloud Profiler (Go, Java, Node, Python agents); Parca or Pyroscope on GKE | CodeGuru Profiler (Java, Python); Parca or Pyroscope on EKS |
| Steal and burstable CPU | shared-core E2 types burst then cap; `st` in the guest | T-family credits; `CPUCreditBalance`; `st` in the guest |
| Per-pod CPU without nodes | Autopilot: you pay for requests; limits equal requests unless bursting is enabled | Fargate: the task size is the cap |

## Check yourself

1. A pod with `limits.cpu: 200m` handles requests that each need 50 ms of CPU. What's the
   minimum latency of a single request on an idle node, and why?
2. `vmstat` shows `r` = 3 on a 16-CPU host, but a service's latency doubled. Where could the
   CPU saturation be that `vmstat` doesn't show?
3. What's the difference between `cswch/s` and `nvcswch/s`, and what does a high value of
   each suggest?
4. Two engineers disagree: one wants to remove CPU limits from latency-sensitive services,
   the other says that lets one service starve the rest. What protects neighbours when
   there's no limit, and when does that protection kick in?
5. `top` shows 30% `wa`. Is the CPU busy? What do you run next?
6. A flame graph has a wide tower whose top frame is `[unknown]`. What went wrong, and how
   do you fix it for next time?

<details>
<summary>Answers</summary>

1. 200m is 20 ms of quota per 100 ms period. 50 ms of work needs three periods: 20 ms, wait,
   20 ms, wait, 10 ms. It finishes around 210 ms, even with every other CPU idle.
2. In a cgroup: the pod's own `cpu.max` quota. Its `cpu.stat` `nr_throttled` and
   `cpu.pressure` show it; host-level `vmstat` and `mpstat` don't. (Or steal, on a VM.)
3. Voluntary switches: the thread blocked (I/O, lock, sleep) and gave up the CPU. Many of
   them means it's waiting on something. Non-voluntary: the scheduler took the CPU away while
   the thread still wanted it. Many of them means contention for CPU (or throttling).
4. `requests.cpu`, which becomes `cpu.weight`: when the node is contended, CPU is shared in
   proportion to requests, so each pod gets at least its request. It only matters under
   contention; on an idle node an unlimited pod can use spare CPU. Limits are a ceiling even
   when there's no contention.
5. No: iowait is idle time with I/O outstanding. Any runnable thread could use that CPU.
   Next: `iostat -xz 1` for the devices' queue and `await`, and `pidstat -d 1` for which
   process does the I/O (l04).
6. The stack couldn't be walked or symbolised: missing frame pointers, stripped binaries, or
   a JIT without a perf map. Build with frame pointers (or use DWARF unwinding), keep symbols
   available, enable the runtime's perf map support, and test profiling before an incident.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a quote service on the `practice` cluster
answers in 40 ms on a laptop and in seconds on the cluster, with the node mostly idle and
the team's quota nearly unused. Prove where the time goes, then resource it so it meets a
p99 target under load, inside the team's quota, without cutting the work it does.

## Further reading

- *Systems Performance*, 2nd ed. (Brendan Gregg): ch 6 (CPUs: utilization vs saturation,
  run-queue latency, load averages, `mpstat`/`pidstat`/`vmstat`, profiling and flame graphs),
  ch 11 (cloud: CPU shares vs bandwidth limits, steal, the bursting trap), ch 13 (`perf`).
- Kernel docs: [CFS Bandwidth Control](https://docs.kernel.org/scheduler/sched-bwc.html),
  [Control Group v2: CPU](https://docs.kernel.org/admin-guide/cgroup-v2.html#cpu),
  [PSI](https://docs.kernel.org/accounting/psi.html).
- Kubernetes: [Resource management for pods and containers](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/).
- Go: [container-aware GOMAXPROCS](https://go.dev/blog/container-aware-gomaxprocs) (Go 1.25).
- Brendan Gregg, [CPU Flame Graphs](https://www.brendangregg.com/FlameGraphs/cpuflamegraphs.html);
  [perf wiki](https://perfwiki.github.io/main/).
- GKE: [Cloud Profiler](https://cloud.google.com/profiler/docs/about-profiler).
