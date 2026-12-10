# 22 Linux performance and debugging

"The node is slow and nobody knows why", worked with a method instead of a favourite tool:
the USE and RED methods, then CPU, memory, disk and filesystems, network and system calls,
and eBPF, each applied to a host and to containers on Kubernetes, where the resource that's
saturated is often a cgroup limit on a node that looks idle. *(Gregg; Rice)*

l01 sets the method (problem statement, USE for every resource including limits, on-CPU vs
off-CPU, percentiles and histograms instead of averages) that every later lesson uses. l02
to l05 each take one resource down to the mechanism: CFS quotas and throttling, page cache
and the OOM killer, IOPS and fsync and the two kinds of "full", socket queues and the system
calls a process waits in. l06 shows the eBPF tools that answer what the counters can't, and
the Kubernetes projects built on them.

It builds on [f10 The troubleshooting method](../00-fundamentals/f10-troubleshooting-method/),
the Linux internals drills [e4-e11](../00-fundamentals/drills/),
[04 Containers](../04-containers/) (namespaces, cgroups),
[05 l02 Resources and QoS](../05-kubernetes-core/l02-resources-qos/) and
[12 Observability](../12-observability/), and doesn't repeat them.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Method first: USE, RED, a first-minute checklist, and why averages lie](l01-method-use-red/) | investigation: a slot with a random saturated resource; name it, the culprit and the cgroup file that proves it (repeatable) | Docker, `sysstat`, python3 |
| l02 | [CPU: load, run queues, throttling and profiles](l02-cpu/) | break/fix: a throttled service must meet a p99 under load, inside its quota, without cutting its work | k3d `practice`, kubectl, jq |
| l03 | [Memory: page cache, working set, pressure and the OOM killer](l03-memory/) | break/fix: a Job OOMKilled with a small heap; prove what fills the cgroup and make it fit under a fixed ceiling | k3d `practice`, kubectl, jq, python3 |
| l04 | [Disk and filesystems: IOPS, latency, queues, fsync, and "full" that isn't](l04-disk-and-filesystems/) | break/fix, live: `ENOSPC` with free space on two tmpfs filesystems; fix causes without a restart | Docker, python3 |
| l05 | [Network and syscalls: ss, nstat, DNS, strace and /proc](l05-network-and-syscalls/) | break/fix: a local service at 400 ms and no CPU; find the wait with strace and ss, fix it without hiding it | Docker, curl, python3 |
| l06 | [eBPF for observability: tracing the kernel safely, and the tools built on it](l06-ebpf-observability/) | investigation: read captured BCC tool output from a replaced node | python3 (live tracing optional, needs root) |

Order: l01 first. l02-l05 in any order. l06 last; it reads output from the tools of every
earlier lesson.

## What runs where, and what it needs

- **No root anywhere in setup or grading.** l01, l04 and l05 run their load inside Docker
  containers capped with `--cpus`, `--memory` and `--pids-limit`, named `m22-l0N`, labelled
  `course=platform-engineering`, which stop themselves after an hour; `teardown.sh` removes
  them. l04's "disks" are tmpfs mounts inside its container, so nothing touches a real disk.
  l05 publishes on `127.0.0.1:18522` only.
- l02 and l03 use the k3d `practice` cluster in namespaces `m22-l02` and `m22-l03`, with the
  `python:3.12-alpine` image.
- Images: `python:3.12-alpine` (l01, l02, l03) and `nicolaka/netshoot:v0.13` (l04, l05: it
  carries `strace`, `ss`, `nstat`, `lsof` and Python). The Docker challenges pull them pinned by
  digest on first run (about 20 MB and 180 MB).
- Host tools: `sysstat` (`pidstat`, `mpstat`, `iostat`), `procps`, `iproute2` (`ss`,
  `nstat`) and `strace`. On Debian or Ubuntu: `sudo apt install sysstat strace`.
- `perf` and the eBPF tools need root (or `CAP_PERFMON` and `CAP_BPF`). The lessons show
  them in optional "Try it" steps for a machine where you have root; no challenge depends on
  them. l06's challenge is graded from captured output for that reason.

## Prerequisites

- [f01 Shell and Linux](../00-fundamentals/f01-shell-linux/) and
  [f02 Networking](../00-fundamentals/f02-networking/).
- [04 l01 Container internals](../04-containers/l01-container-internals/) (where a
  container's cgroup files are).
- [05 l02 Resources and QoS](../05-kubernetes-core/l02-resources-qos/) (requests, limits,
  QoS classes).
- Percentiles and histograms from [12 l01](../12-observability/l01-metrics-and-prometheus/)
  help for l01 and l06.
