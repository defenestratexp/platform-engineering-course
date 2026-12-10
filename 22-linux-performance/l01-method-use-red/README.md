# l01 Method first: USE, RED, a first-minute checklist, and why averages lie

By the end you can open a slow Linux host (or a container on one) and work it with a
method instead of a favourite tool: state the problem, sweep every resource for errors,
saturation and utilization, include the limits that cgroups impose, tell on-CPU time from
off-CPU time, and summarise latency with percentiles and histograms rather than an average.

## Why it matters on a platform team

"The node is slow" arrives with no detail and a lot of opinions. The engineer who
answers it fastest is rarely the one who knows the most flags; it's the one who checks
resources in a fixed order, writes down what was ruled out, and doesn't stop at the
first big number. On a shared GKE node pool you also have to prove *whose* problem it is:
the node, a noisy neighbour, or a container hitting its own limit while the node looks
idle. Every other lesson in this module assumes the method from this one.

This lesson builds on [f10 The troubleshooting method](../../00-fundamentals/f10-troubleshooting-method/)
(problem statement, one change at a time) and the Linux internals drills in
[00 Fundamentals: drills](../../00-fundamentals/drills/) (e4-e11), which open with the same
USE pass. It doesn't repeat them.

## Concepts

### Four words people mix up

- **Latency**: how long one operation waits or takes. Always say *which* span: DNS lookup,
  TCP connect, time to first byte, the whole request, one disk I/O. "Latency went up" with
  no span is not a finding.
- **Throughput**: work completed per second (requests/s, MB/s, IOPS).
- **Utilization**: how busy a resource was over an interval. For a CPU or a disk this is
  *time-based*: the fraction of the interval it was doing something. 60% busy means idle
  40% of the time, not "40% capacity left" (a device that serves requests in parallel can
  be 100% busy and still accept more).
- **Saturation**: work that wants the resource but has to wait for it: threads in the run
  queue, I/O requests in the device queue, allocations stalled while the kernel reclaims
  memory, SYNs dropped because a listen queue is full. Any sustained saturation is someone
  waiting.

Latency is the most useful of the four, because it converts everything into the same unit.
"This request spends 180 ms of its 200 ms waiting for a lock" tells you the most you can
gain by fixing the lock. "The disk does 900 IOPS" tells you nothing until you know how long
each one took and whether anyone was waiting for it.

### The USE method: for every resource, errors, saturation, utilization

USE is a checklist generator. You list the resources first, then ask three questions of
each:

1. **Errors**: is it failing? Error counters are cheap to read and unambiguous: non-zero
   and climbing is a lead.
2. **Saturation**: is work queuing for it?
3. **Utilization**: how busy is it?

Check errors and saturation before utilization. A resource at 95% utilization with no
queue is fine; a resource at 40% average with a queue is already hurting someone (the
average is hiding bursts at 100%).

The resource list is where people cut corners. On a Linux host it is at least:

| Resource | Utilization | Saturation | Errors |
|---|---|---|---|
| CPU | busy % per CPU (`mpstat -P ALL`) | run queue length and run-queue wait (`vmstat` `r`, `/proc/pressure/cpu`) | rare: machine-check events in the kernel log |
| Memory | used vs available (`free`, `/proc/meminfo`) | reclaim, swapping, `/proc/pressure/memory` | OOM kills, allocation failures |
| Disk | `%util` per device (`iostat -x`) | queue size, `await` growth, `/proc/pressure/io` | device errors in the kernel log |
| Network | throughput vs link speed (`sar -n DEV`, `ip -s link`) | drops, overruns, listen-queue overflows (`nstat`) | interface errors, retransmits |
| **Software limits** | open files vs `ulimit -n`; PIDs vs `pids.max`; conntrack entries vs `nf_conntrack_max` | callers blocked on a pool, a lock or a full table | `EMFILE`, `EAGAIN` on fork, `table full` |
| **cgroup limits** | CPU used vs `cpu.max`; memory vs `memory.max` | `cpu.stat` `nr_throttled`; `cpu.pressure`, `memory.pressure` of the group | `memory.events` `oom_kill`; `pids.events` `max` |

The last two rows are the ones that matter most on Kubernetes. A container with a 1-CPU
limit on a 16-core node is **saturated at 1 CPU**: the node shows 6% busy and plenty of
idle cores while every thread in that container waits for the next CFS period. A host-level
dashboard will tell you the node is fine, and it is. The resource that's saturated is the
limit. ([04 l01](../../04-containers/l01-container-internals/) shows where these cgroup files
live; [05 l02](../../05-kubernetes-core/l02-resources-qos/) shows how requests and limits
become them.)

If you can't measure a cell, write "unknown" in it. A known unknown is a gap you can close;
a cell you silently skipped is where the answer usually is.

### RED for services, USE for resources

USE looks at resources from the bottom up. **RED** looks at a service from the top down:
for every service, its **R**ate (requests per second), **E**rrors (failed requests per
second) and **D**uration (the latency distribution). It's what your service dashboards
already show ([12 l01](../../12-observability/l01-metrics-and-prometheus/)).

They answer different questions and you need both:

- RED tells you *which* service is unhealthy and *when* it started.
- USE tells you *which resource* it's waiting on.

RED also gives you a quick split between two kinds of slow:

- **Rate up, duration up**: more work arrived. It's a load problem; scaling out or
  shedding load helps.
- **Rate flat, duration up**: the same work got slower. Something inside changed: a lock,
  a dependency, a limit, a noisy neighbour. Adding replicas just costs more.

### Your first minute on a slow host

Before any tracing tool, a fixed sweep of the cheap counters. This is the version used in
this course; write your own and keep it in your notes. Each command takes a second or two
and has almost no overhead.

```bash
uptime                                   # load averages: is it rising (1m > 15m) or falling?
cat /proc/pressure/{cpu,memory,io}       # PSI: % of time tasks stalled on each resource
journalctl -k --since -15min | tail -20  # kernel: OOM kills, I/O errors, drops (dmesg -T if allowed)
vmstat -w 1 5                            # r (runnable), b (blocked), si/so (swap), us/sy/wa/st
mpstat -P ALL 1 3                        # one hot CPU hides in an average
pidstat -u 1 3                           # which processes use the CPU, user vs system
iostat -xz 1 3                           # per device: r/s w/s, await, aqu-sz, %util
free -m                                  # "available", not "free"
ss -s; nstat -az TcpExtListenOverflows TcpRetransSegs   # sockets, listen drops, retransmits
```

And for a container or pod you suspect, read its cgroup (the path comes from
`/proc/<pid>/cgroup`):

```bash
CG=/sys/fs/cgroup$(cut -d: -f3 /proc/<pid>/cgroup)
cat $CG/cpu.max $CG/cpu.stat $CG/cpu.pressure
cat $CG/memory.max $CG/memory.current $CG/memory.events $CG/memory.pressure
cat $CG/pids.max $CG/pids.current $CG/pids.events
```

Three reading rules:

- The **first line** of `vmstat`, `iostat` and `mpstat` is an average since boot. Ignore
  it; read the interval lines.
- `top`, `free`, `uptime` and `vmstat` inside a container mostly report the **host**, not
  the container. Read the cgroup files instead.
- **Load average on Linux** counts runnable tasks *plus* tasks in uninterruptible sleep
  (usually waiting for disk or a kernel lock). A load of 20 on 16 CPUs can be idle CPUs and
  a stuck NFS mount. Use it for the trend, then move on to PSI and per-CPU numbers.

### PSI: saturation as a percentage

Pressure stall information (PSI, kernel 4.20+) is the cleanest saturation signal Linux
has. `/proc/pressure/cpu`, `memory` and `io` (and the same files inside each cgroup) look
like this:

```
some avg10=12.40 avg60=8.02 avg300=2.10 total=93182211
full avg10=0.00 avg60=0.00 avg300=0.00 total=0
```

- `some`: the share of wall time in which **at least one** task was stalled waiting for
  the resource, averaged over 10 s, 60 s and 300 s.
- `full`: the share in which **all** non-idle tasks were stalled at once (nothing useful
  was running). For CPU at the system level `full` is always zero; for a cgroup it can be
  non-zero.
- `total`: cumulative stall time in microseconds. Two readings give you an exact rate.

`some avg10=12.40` on a container's `cpu.pressure` means: in the last 10 seconds, for
12.4% of the time, something in that container wanted a CPU and couldn't have one. That is
a sentence you can put in a ticket.

### On-CPU and off-CPU time

A slow request spends its time in one of two states:

- **On-CPU**: actually executing instructions (user code or the kernel on its behalf).
  CPU profilers (`perf`, l02) see this.
- **Off-CPU**: not running. Waiting for disk, for the network, for a lock, for a child
  process, for a timer, or **runnable but waiting for a CPU** (run-queue latency,
  including CFS throttling).

The fastest split you can make, before any profiler:

```bash
/usr/bin/time -v ./slow-thing     # compare Elapsed (wall clock) with User + System time
```

If wall time is 2.0 s and user + system is 1.9 s, it's CPU-bound: profile it. If wall
time is 2.0 s and user + system is 0.1 s, it spent 95% of its life waiting, and no CPU
profile will show you why; look at what it's blocked on (`/proc/<pid>/wchan`,
`/proc/<pid>/stack` as root, `strace` in l05, off-CPU tracing in l06). For a running
process, `pidstat -u -p <pid> 1` shows the same split per second: a process that's slow
at 3% CPU is off-CPU.

Off-CPU time is where most production latency lives, and it's invisible to the tools
most people reach for first.

### Why averages lie

An average is one number standing in for a distribution, and latency distributions are
rarely the shape an average assumes.

- **Tails**: 990 requests at 20 ms and 10 at 2 s average 39.8 ms. The average looks
  healthy; one user in a hundred waits two seconds, and a page that makes 50 backend
  calls hits that tail on most loads.
- **Two modes**: cache hits at 1 ms and misses at 40 ms, 80/20, average 8.8 ms. Almost no
  request takes 8.8 ms. The average sits in the gap between two humps.
- **Intervals**: a disk at 100% for 10 seconds and idle for 50 averages 17% over a minute.
  Coarse dashboards hide bursts; drop to 1-second samples while you investigate.

What to use instead:

- **Percentiles**: p50 (the typical request), p95/p99 (the tail users notice), max (the
  outlier you should look at individually). Percentiles don't average: the mean of ten
  pods' p99s is not the service's p99. Aggregate histograms, then take the percentile.
- **Histograms**: counts per latency bucket. They show the shape: one hump, two humps,
  a long tail. Latency **heat maps** (time on x, latency bucket on y, colour = count) are
  histograms over time, and show a second mode appearing at 14:02 at a glance.
- Log-scale buckets (1, 2, 4, 8 ... ms), which is how Prometheus histograms and the eBPF
  tools in l06 report latency.

### Anti-methods to recognise in yourself

- **Streetlight**: running the tools you know because you know them (`top`, then `top`
  again).
- **Random change**: changing tunables until the graph moves, then never knowing why.
- **Blame someone else**: "it's the network" with no measurement. Sometimes it is the
  network; bring the retransmit counter.
- **Stopping at the first anomaly**: the first big number you find is a candidate, not
  the cause. Prove it: does it explain the symptom's size and its start time?

## Try it

Run the first-minute sweep on your own machine, idle, so you know what normal looks like.
Then give it something to find. This starts a container capped at half a CPU and runs two
busy loops inside it for 60 seconds:

```bash
docker run -d --rm --name use-demo --cpus 0.5 python:3.12-alpine \
  timeout 60 sh -c 'python3 -c "while 1: pass" & python3 -c "while 1: pass"'

mpstat 1 3                       # the host: mostly idle
CG=/sys/fs/cgroup/system.slice/docker-$(docker inspect -f '{{.Id}}' use-demo).scope
cat $CG/cpu.max                  # 50000 100000: half a CPU
grep -E 'nr_periods|nr_throttled|throttled_usec' $CG/cpu.stat
sleep 5; grep -E 'nr_periods|nr_throttled' $CG/cpu.stat   # throttled in nearly every period
cat $CG/cpu.pressure             # some avg10 climbing fast: something is waiting most of the time
pidstat -u 1 3 | grep python3    # two processes sharing 50%; %wait (runnable, not running) near 75%
```

The host is idle and the container is saturated. That's the gap a node-level dashboard
can't show you. (If the cgroup path doesn't exist, your Docker uses the `cgroupfs` driver:
`cat /proc/$(docker inspect -f '{{.State.Pid}}' use-demo)/cgroup` gives the path.)

Now the averaging trap, with numbers you control:

```bash
python3 - <<'PY'
import random, statistics
lat = [random.gauss(1.0, 0.2) for _ in range(8000)] + [random.gauss(40, 5) for _ in range(2000)]
lat.sort()
pct = lambda p: lat[int(p / 100 * len(lat)) - 1]
print(f"mean {statistics.mean(lat):.1f} ms  p50 {pct(50):.1f}  p90 {pct(90):.1f}  p99 {pct(99):.1f}")
for lo in [0.5, 1, 2, 4, 8, 16, 32, 64]:
    n = sum(lo <= x < lo * 2 for x in lat)
    print(f"[{lo:>4}, {lo*2:>4}) ms {n:6d} {'#' * (n // 200)}")
PY
```

The mean comes out near 9 ms, a latency almost no request had. The histogram shows the two
humps.

## Common mistakes

- **Reading host metrics for a container problem.** The node is at 6% CPU; the pod is
  throttled 90% of periods. Both are true. Check the limit as a resource.
- **Treating load average as CPU load.** It includes tasks blocked on I/O; on Linux it
  isn't a CPU queue length.
- **Reading `free` instead of `available`.** Free memory near zero with gigabytes of page
  cache is a healthy machine.
- **Trusting the first line** of `vmstat` / `iostat` / `mpstat` (since boot).
- **Averaging percentiles** across pods or time windows.
- **Calling the biggest process the culprit.** The process with the most RSS is often a
  cache doing its job. The culprit is the one that explains the symptom and its timing.
- **Fixing before writing down the evidence.** The fix (a restart, a rollout) destroys the
  state you needed to prove the cause.

## AWS ↔ GCP

| Concern | GCP | AWS |
|---|---|---|
| Host metrics agent | Ops Agent on Compute Engine; GKE system metrics (node and container CPU, memory, throttling) in Cloud Monitoring | CloudWatch agent; Container Insights for EKS |
| Pressure and throttling on Kubernetes | `container/cpu/request_utilization`, `limit_utilization`; Managed Service for Prometheus with cAdvisor's `container_cpu_cfs_throttled_periods_total` | Container Insights, or Amazon Managed Service for Prometheus with the same cAdvisor metrics |
| Steal (noisy neighbour on the hypervisor) | `st` in `vmstat` / `%steal` in `mpstat` inside the VM; shared-core (e2-micro/small) machine types burst and are capped | the same counters; burstable T instances spend CPU credits and are capped when they run out |
| Latency distributions | Cloud Monitoring distribution metrics and heat maps | CloudWatch percentiles (pNN statistics) |

## Check yourself

1. A node shows 8% CPU utilization and a pod on it reports high latency. Name the cgroup
   files you'd read, and what values would confirm the pod is CPU-saturated.
2. Why does USE check errors and saturation before utilization?
3. A batch job's wall time is 300 s and its user + system CPU time is 20 s. What kind of
   problem is it, and which tools are now useless?
4. Request rate is flat; p99 duration doubled at 10:40. Load or something else, and what
   does that rule out?
5. Ten pods each report a p99 of 120 ms. Can you say the service's p99 is 120 ms? What
   would you aggregate instead?
6. `/proc/pressure/memory` shows `full avg10=30.00`. What does that mean in plain words?

<details>
<summary>Answers</summary>

1. The pod container's `cpu.max` (the quota), `cpu.stat` (`nr_throttled` rising as a large
   share of `nr_periods`, `throttled_usec` growing) and `cpu.pressure` (`some avg10` well
   above zero). Those show the limit is saturated while the node is not.
2. Errors are cheap and unambiguous, and saturation means someone is already waiting.
   Utilization is an average over an interval and can look moderate while bursts hit 100%.
   High utilization with no queue isn't a problem yet.
3. Off-CPU: it waited for 280 of its 300 seconds. CPU profilers and `top` won't explain
   it; look at what it's blocked on (wchan, strace, off-CPU tracing, the disk or network it
   depends on, locks).
4. Not load: the same amount of work got slower. Something changed inside or underneath the
   service (a deploy, a dependency, a limit, a neighbour, a disk). Scaling out isn't the
   fix.
5. No. Percentiles don't average or combine; the service's p99 can be higher than any
   pod's if one pod is much slower. Aggregate the latency histograms (sum the bucket
   counts) and compute the percentile from the total.
6. For 30% of the last 10 seconds, every task that wanted to run was stalled waiting on
   memory (reclaim, swap-in, refaults) at the same time. Nothing useful happened for 3 of
   those 10 seconds.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a small slot running an api and five
background workers has a problem the host dashboards can't see. Work it with USE from the
host, name the saturated resource, the process responsible and the cgroup file that proves
it. Each run of `setup.sh` picks a new incident, so you can repeat it.

## Further reading

- *Systems Performance*, 2nd ed. (Brendan Gregg): ch 1 (latency, observability vs
  experimentation, the first-minute idea), ch 2 (methodologies: USE, RED, workload
  characterization, latency analysis, statistics and visualizations), ch 4 (where the
  counters come from: `/proc`, `/sys`, delay accounting, PSI), ch 11 (resource controls as
  resources inside containers).
- Kernel docs: [PSI - Pressure Stall Information](https://docs.kernel.org/accounting/psi.html),
  [Control Group v2](https://docs.kernel.org/admin-guide/cgroup-v2.html) (`cpu.stat`,
  `memory.events`, `pids.events`).
- Brendan Gregg, [The USE Method](https://www.brendangregg.com/usemethod.html) and the
  [Linux performance checklist](https://www.brendangregg.com/USEmethod/use-linux.html).
- Tom Wilkie, [The RED Method](https://grafana.com/blog/2018/08/02/the-red-method-how-to-instrument-your-services/).
- Man pages: `vmstat(8)`, `mpstat(1)`, `pidstat(1)`, `iostat(1)`, `proc(5)`.
- GKE: [System metrics](https://cloud.google.com/kubernetes-engine/docs/how-to/configure-metrics)
  and [Ops Agent](https://cloud.google.com/monitoring/agent/ops-agent).
