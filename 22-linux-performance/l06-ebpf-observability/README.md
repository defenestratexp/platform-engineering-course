# l06 eBPF for observability: tracing the kernel safely, and the tools built on it

By the end you can explain what an eBPF program is and why the kernel lets you load one
(the verifier, maps, helpers, the JIT), choose between kprobes, tracepoints, fentry and
uprobes, read the output of the standard BCC tools (`execsnoop`, `opensnoop`, `biolatency`,
`runqlat`, `tcpretrans`), write a bpftrace one-liner, say what CO-RE and BTF are for, and
describe how Cilium, Hubble, Tetragon, Pixie and Parca use the same machinery on Kubernetes.

## Why it matters on a platform team

Every tool in l01-l05 has a gap. Counters tell you how much, not which request. `strace`
tells you which call, at a cost the production service pays. Profilers see on-CPU time and
miss the waiting. eBPF closes most of those gaps: it lets you ask the kernel a precise
question ("histogram of block I/O latency per disk", "every process started in the last
10 seconds and its parent", "every TCP retransmit with its addresses") and answers it with
in-kernel aggregation, low overhead and no change to the application. It also underpins the
networking and security layers a modern GKE platform runs on (Dataplane V2 is Cilium). A
platform engineer needs to read its output, know its costs, and know when it's the right
tool.

## Concepts

### What eBPF is

eBPF lets you load a small program into the running kernel and attach it to an event. When
the event fires (a function is entered, a tracepoint is hit, a packet arrives, a timer ticks),
the program runs in kernel context, looks at the event's data, and usually updates a **map**
that a user-space tool reads.

The pieces, in the order they matter at load time:

1. **The program** is written in restricted C (or bpftrace's own language, or Rust/Go via
   libraries) and compiled to eBPF bytecode: a small 64-bit instruction set with eleven
   registers.
2. **The `bpf()` system call** loads it. This needs privilege (below).
3. **The verifier** checks the program before it can run: every path terminates, every
   memory access is in bounds and to memory the program is allowed to touch, no
   uninitialised reads, only permitted helper functions for that program type, and a bound
   on complexity. A program the verifier can't prove safe is rejected with a log explaining
   why. This is what makes eBPF different from a kernel module: a bug can't crash the
   kernel, it fails to load.
4. **The JIT** compiles the verified bytecode to native machine code, so it runs at near-native
   speed.
5. **Attach**: the program is connected to its hook. It now runs for every matching event
   from every process on the machine, including ones started before it was loaded.
6. **Maps** are the shared data structures: hash tables, arrays, per-CPU variants, ring
   buffers, histograms, stack-trace tables. The program writes to them in kernel; the
   user-space tool reads them. Aggregating in kernel (count, sum, histogram) and copying out
   only the summary is why eBPF tools are cheap where `strace` and `tcpdump` are not.
7. **Helpers** (and the less stable **kfuncs**) are the kernel functions a program may call:
   read the current PID and command name, get a timestamp, read memory safely, look up a map,
   capture a stack.

### Where you can attach

| Hook | What it is | Stability |
|---|---|---|
| **tracepoint** | a named, documented instrumentation point compiled into the kernel (`sched:sched_switch`, `block:block_rq_complete`, `tcp:tcp_retransmit_skb`, `syscalls:sys_enter_openat`) | stable across versions: the first choice |
| **raw tracepoint, `tp_btf`** | the same points with less argument processing; typed via BTF | stable, faster |
| **kprobe / kretprobe** | any (non-inlined) kernel function's entry / return | **unstable**: internal function names and arguments change between kernel versions; inlined functions can't be probed |
| **fentry / fexit** | function entry/exit through BPF trampolines (kernel 5.5+ on x86) | as unstable as kprobes, but cheaper, and `fexit` sees arguments and return value together |
| **uprobe / uretprobe** | a function in a user-space binary or library (`libc.so.6:malloc`, an OpenSSL function) | tied to that binary's build: paths differ per distro and container; a static binary doesn't use the shared library you probed |
| **USDT** | static probes compiled into applications (some runtimes and databases ship them) | stable if the build includes them |
| **perf events** | timers (`profile:hz:99`), hardware counters | stable; this is how eBPF profilers sample stacks |
| **networking hooks** | XDP (driver level), TC (traffic control), sockets, cgroup socket hooks | Cilium's data plane; not tracing, but the same machinery |
| **LSM** | Linux Security Module hooks; the program's return value can deny an action | used by runtime-security tools |

Rule of thumb: **tracepoint if one exists, kprobe or fentry when there's no tracepoint, uprobe
for application internals.** A tool built on kprobes is a tool you retest at every kernel
upgrade.

### Privileges

Loading tracing programs needs **`CAP_BPF` plus `CAP_PERFMON`** (kernel 5.8+), or
`CAP_SYS_ADMIN` on older kernels; networking programs need `CAP_NET_ADMIN` with `CAP_BPF`.
Most distributions also set `kernel.unprivileged_bpf_disabled` so that unprivileged users
can't load programs at all. In practice: **eBPF observability is root's tool.** On a laptop,
`sudo`. On a Kubernetes node, a privileged pod or DaemonSet (that's what Cilium, Tetragon,
Pixie and Parca's agents are), or `kubectl debug node/...` with a privileged profile.
Granting it is a real decision: a process that can load tracing programs can read memory of
every process on the node.

### The front ends: BCC, bpftrace, libbpf

- **BCC** is a toolkit and a collection of ready-made tools (`execsnoop`, `opensnoop`,
  `biolatency`, `runqlat`, `tcpretrans`, `offcputime`, `profile` and about a hundred more).
  The classic BCC tools compile their C at startup on the target machine, so they need
  clang and kernel headers there and take a few seconds to start. Ubuntu packages them as
  `bpfcc-tools` with a `-bpfcc` suffix (`execsnoop-bpfcc`).
- **bpftrace** is a small language for one-liners and short scripts: probe, optional filter,
  action. Good for questions you'll ask once. It ships its own versions of many classic tools
  (`biolatency.bt`, `execsnoop.bt`).
- **libbpf + CO-RE** is how production tools are built. **BTF** (BPF Type Format) is compact
  type information the kernel exposes about itself (`/sys/kernel/btf/vmlinux` on 5.4+).
  **CO-RE** ("compile once, run everywhere") compiles the program once with relocation
  records; at load time libbpf reads the running kernel's BTF and patches struct field offsets
  to match. One binary, no compiler on the node, works across kernel versions. BCC's
  `libbpf-tools/` are CO-RE rewrites of its classics; Go programs use `cilium/ebpf`.

### The tools you'll reach for first

Each answers a question from l01-l05 that counters couldn't:

| Question | Tool | What its output shows |
|---|---|---|
| What processes are being started? (short-lived ones `top` never sees) | `execsnoop` | one line per `exec`: parent PID, PID, return code, arguments |
| What files does it open, and which fail? | `opensnoop` (`-x` for failures only) | PID, command, fd (or -1), error number (2 = ENOENT, 13 = EACCES), path |
| How long do disk I/Os take, per disk? | `biolatency` (`-D` per disk) | a log2 histogram of block I/O latency: shows two modes, tails |
| How long do threads wait for a CPU? | `runqlat` (`-p PID`, `--pidnss` per container) | a histogram of run-queue latency (l02's saturation) |
| Where are TCP retransmits happening? | `tcpretrans` | one line per retransmit: local and remote address, state |
| Why is it slow but not on CPU? | `offcputime` | stacks and time spent blocked |
| What's on CPU? | `profile` | sampled stacks, ready for a flame graph |

Reading a log2 histogram: each row is a bucket `[lo, hi]` with a count, so `256 -> 511 : 1873`
means 1,873 events took between 256 and 511 microseconds. Percentiles come from cumulative
counts: to find the bucket with the p99, add counts from the top until you pass 99% of the
total. Two separate humps means two populations (cache hits and misses, a fast and a slow
device path, local and remote); describing them with one average would be wrong (l01).

### Overhead

eBPF is cheap, not free. Cost is per event: a tracepoint or kprobe costs tens to hundreds of
nanoseconds, a uprobe more than a microsecond (it traps into the kernel). Tracing disk I/O
(hundreds to thousands per second) is negligible; tracing every scheduler switch or every
`malloc` (millions per second) is not. Check the event rate first: a bpftrace `count()` for
a few seconds tells you. Prefer tools that aggregate in kernel (histograms, counts) over tools
that print every event.

### On Kubernetes

The same programs, packaged as DaemonSets with privilege:

- **Cilium** (GKE Dataplane V2): Service load balancing and network policy in eBPF instead of
  iptables, so no conntrack-per-Service scaling wall (l05). **Hubble** exposes flow logs and
  per-pod network metrics (drops with reasons, DNS latency, HTTP status) from the same data
  path.
- **Tetragon**: security observability and enforcement: process execs, file access, network
  connections, with Kubernetes identity attached, and the ability to kill or block.
- **Pixie**: automatic protocol tracing (HTTP, gRPC, SQL, DNS) via kprobes and uprobes on
  TLS libraries, with no code changes.
- **Parca, Pyroscope (eBPF agent), Google Cloud Profiler's agentless options**: continuous
  profiling of every process on a node with perf-event sampling, which is how l02's flame graph
  becomes always-on.
- **Inspektor Gadget**: BCC-style tools (`trace exec`, `trace open`, `top tcp`) run on demand
  across a cluster, with output labelled by namespace and pod.

On GKE, ad hoc tracing on a node is possible on Standard clusters (privileged debug pods;
Container-Optimized OS has `toolbox` for tools), and restricted on Autopilot, where
privileged pods are limited to approved partner workloads. Plan which of these an on-call
engineer may use before the incident.

## Try it

The challenge is offline, so it needs no privileges. This section is the live version, and it
**requires root** (or `CAP_BPF` and `CAP_PERFMON`) on a machine where tracing is acceptable:
your own Linux laptop or a lab VM, not a shared host. On Ubuntu:
`sudo apt install bpfcc-tools bpftrace`. These commands follow the tools' documented usage;
they are not exercised by any `verify.sh` here.

Can you load programs, and does the kernel have BTF?

```bash
ls -l /sys/kernel/btf/vmlinux
sysctl kernel.unprivileged_bpf_disabled
sudo bpftrace -l 'tracepoint:tcp:*'        # list available tracepoints
```

Every process started, with its parent, for 10 seconds (open a browser or run a build to
see it fill):

```bash
sudo timeout 10 execsnoop-bpfcc -T
```

Files that fail to open, system-wide:

```bash
sudo timeout 10 opensnoop-bpfcc -x
```

Disk latency per device, one 10-second histogram (run the fsync loop from l04 alongside):

```bash
sudo biolatency-bpfcc -D 10 1
```

bpftrace one-liners. Count system calls by process for 5 seconds:

```bash
sudo bpftrace -e 'tracepoint:raw_syscalls:sys_enter { @[comm] = count(); } interval:s:5 { exit(); }'
```

Who opens which file, from the stable syscall tracepoint:

```bash
sudo bpftrace -e 'tracepoint:syscalls:sys_enter_openat { printf("%-16s %s\n", comm, str(args.filename)); }'
```

A histogram of `read()` sizes for one command name:

```bash
sudo bpftrace -e 'tracepoint:syscalls:sys_exit_read /comm == "python3"/ { @bytes = hist(args.ret); }'
```

Ctrl-C prints the maps. Note what you didn't have to do: restart anything, change any code,
or slow any process down by more than a few percent.

## Common mistakes

- **Building on kprobes when a tracepoint exists**, and finding out at the next kernel
  upgrade.
- **Tracing a very high-rate event** (every context switch, every `malloc`) in production
  without measuring the rate first.
- **Reading a histogram's average.** The point of the histogram is the shape: modes and tail.
- **Forgetting the container boundary**: tools run on the node see every pod; PIDs in their
  output are node PIDs, not the PIDs inside the container. Map them with `/proc/<pid>/cgroup`
  or the tool's container flags.
- **Handing out `CAP_BPF`/`CAP_SYS_ADMIN` casually.** A tracing program can read any process's
  memory on the node.

## AWS ↔ GCP

| Concern | GCP | AWS |
|---|---|---|
| eBPF data plane | GKE Dataplane V2 (Cilium); network policy logging | EKS: VPC CNI with network policy agent (eBPF), or Cilium installed by you |
| Network flow observability | Dataplane V2 observability (Hubble-based) | VPC Flow Logs; Container Network Observability in CloudWatch |
| Continuous profiling | Cloud Profiler; Parca or Pyroscope on GKE | CodeGuru Profiler; Parca or Pyroscope on EKS |
| Ad hoc node tracing | Standard: privileged debug pod, COS `toolbox`; Autopilot: restricted | EKS managed nodes: privileged pod or SSM session; Fargate: not possible |

## Check yourself

1. What does the verifier check, and why is that the reason eBPF is acceptable in production
   where a kernel module isn't?
2. Why do eBPF tools usually cost less than `strace` for the same question?
3. You need a retransmit counter that survives kernel upgrades. Which probe type, and why
   not a kprobe on the function that retransmits?
4. What problem does CO-RE solve, and what does the target node need for it?
5. A `biolatency` histogram for one disk has humps at 256-511 us and 16-32 ms. What might the
   two populations be, and what single number would mislead you?
6. Why do Cilium, Tetragon and Parca all run as privileged DaemonSets, and what does that
   imply for who may deploy them?

<details>
<summary>Answers</summary>

1. That every path terminates, every memory access is valid and bounded, registers and stack
   are initialised before use, only helpers allowed for the program type are called, and the
   program is within complexity limits. Unsafe programs are rejected at load time, so a buggy
   tracing program can't crash or corrupt the kernel, unlike a module, which runs with no
   checks at all.
2. They aggregate in the kernel and copy only summaries to user space, and the probed process
   isn't stopped. `strace` stops the target on every syscall and context-switches to the
   tracer for each one.
3. A tracepoint (`tcp:tcp_retransmit_skb`): a stable, documented interface. A kprobe attaches
   to an internal function whose name, arguments or inlining can change between versions.
4. Kernel struct layouts differ between versions, so a program compiled against one kernel's
   headers reads the wrong offsets on another. CO-RE records relocations at compile time and
   libbpf patches them at load time using the running kernel's BTF. The node needs a kernel
   with BTF (`/sys/kernel/btf/vmlinux`, 5.4+ typically) or a BTF file supplied for it, and no
   compiler or headers.
5. Two I/O paths: for example cache-friendly or sequential I/O served quickly, and I/O that
   waits behind a throttled or remote device, or a mix of reads and synchronous writes. The
   mean (a few ms) would describe almost no actual I/O.
6. Loading tracing and networking programs needs `CAP_BPF` with `CAP_PERFMON` or
   `CAP_NET_ADMIN` (or `CAP_SYS_ADMIN`), and they observe or control the whole node. So they
   are node-level, cluster-admin components: deployed and owned by the platform team, not by
   application teams, and reviewed like any other privileged software.

</details>

## The challenge

[challenge/README.md](challenge/README.md): an on-call engineer ran five eBPF tools on a slow
node and saved the output before the node was replaced. Read the captures and answer eight
questions: what was spawning processes, what kept failing to open, which disk had a slow mode,
where the run-queue tail sits, where retransmits went, which probe is upgrade-safe, and what
privileges the tools needed. No root needed.

## Further reading

- *Learning eBPF* (Liz Rice): ch 1 (what eBPF is and why: safety, dynamic loading, the case
  against sidecars), ch 2-3 (programs, maps, helpers, the JIT), ch 5 (CO-RE, BTF, libbpf),
  ch 6 (the verifier), ch 7 (program and attachment types: kprobes, fentry, tracepoints,
  uprobes, LSM, networking), ch 8-9 (eBPF for networking and security: Cilium, Tetragon).
- *Systems Performance*, 2nd ed. (Brendan Gregg): ch 15 (BPF: BCC and bpftrace, one-liners,
  overhead), ch 4 (static vs dynamic instrumentation, tracepoint stability, overhead by
  event rate), and the BPF tool sections in ch 6-10 (`runqlat`, `biolatency`, `opensnoop`,
  `tcpretrans`).
- [ebpf.io](https://ebpf.io/what-is-ebpf/) (what eBPF is, project landscape).
- Kernel docs: [BPF documentation](https://docs.kernel.org/bpf/index.html),
  [BTF](https://docs.kernel.org/bpf/btf.html).
- [BCC tools](https://github.com/iovisor/bcc#tools), [bpftrace reference](https://github.com/bpftrace/bpftrace/blob/master/man/adoc/bpftrace.adoc).
- [Cilium](https://docs.cilium.io/), [Hubble](https://docs.cilium.io/en/stable/observability/hubble/),
  [Tetragon](https://tetragon.io/docs/), [Parca](https://www.parca.dev/docs/overview),
  [Inspektor Gadget](https://inspektor-gadget.io/docs/latest/).
- GKE: [Dataplane V2](https://cloud.google.com/kubernetes-engine/docs/concepts/dataplane-v2),
  [Dataplane V2 observability](https://cloud.google.com/kubernetes-engine/docs/concepts/about-dpv2-observability).
