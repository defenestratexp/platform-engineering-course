# l05 Network and syscalls: ss, nstat, DNS, strace and /proc

By the end you can read socket state with `ss` (what the queues mean on a listener and on a
connection, where retransmits and RTT show up), check the kernel's network error counters
with `nstat`, spot DNS as the hidden latency in a request, find what a process is waiting on
with `strace` without hurting production more than you have to, and read a process's state
straight from `/proc/<pid>/`.

## Why it matters on a platform team

"It's slow" for a network service usually means it's waiting: for a connection, for a DNS
answer, for a peer that stopped reading, for a backend that accepts nothing. None of that
uses CPU, so l02's tools show an idle process. The answer is in the socket tables and the
system calls, and on Kubernetes it's often in the platform's own pieces: CoreDNS, the
`ndots` setting, conntrack, a Service pointing at a backend that's alive but wedged. The
platform team gets these tickets because the evidence lives below the application.

This builds on [f02 Networking](../../00-fundamentals/f02-networking/) and
[06 Kubernetes networking](../../06-kubernetes-networking/). The drills
[e6 The export worker never finishes](../../00-fundamentals/drills/e6-hung-worker/) (strace on
a hang), [e8 Too many open files](../../00-fundamentals/drills/e8-too-many-open-files/) and
[e11 Conntrack full](../../00-fundamentals/drills/e11-conntrack-full/) practise three of the
failure modes here on their own.

## Concepts

### What `ss` tells you

`ss` reads socket state from the kernel over netlink (it replaced `netstat`). The forms you'll
use most:

```bash
ss -ltnp                  # listening TCP sockets, numeric, with the owning process
ss -tnp state established # live connections
ss -tin dst 192.0.2.10    # per-connection TCP internals for one peer
ss -s                     # counts by state: a quick "what's this box doing"
```

The two queue columns mean different things depending on the socket:

| Socket | `Recv-Q` | `Send-Q` |
|---|---|---|
| **Listening** | connections that finished the handshake and wait for the application to `accept()` them (the **accept queue**) | the accept queue's maximum (the `listen()` backlog, capped by `net.core.somaxconn`) |
| **Established** | bytes received that the application hasn't read yet | bytes sent that the peer hasn't acknowledged yet |

So:

- A listener with `Recv-Q` at or above `Send-Q` has a full accept queue. The kernel is
  **dropping new connection attempts** (it ignores the SYN or the final ACK, and the client
  retries after a second or more). The application isn't calling `accept()` fast enough, or
  at all: wedged worker pool, blocked event loop, stopped process.
- An established connection with a growing `Recv-Q` belongs to an application that stopped
  reading. A growing `Send-Q` means the peer (or the network) isn't keeping up.

`ss -i` adds TCP internals per connection: `rtt:` (smoothed round-trip time and its
variance), `cwnd:` (congestion window), `retrans:` (retransmits in flight / total),
`bytes_retrans`, `unacked`, `lastsnd`/`lastrcv` (ms since the last send/receive). A
connection with a high `retrans` total and an inflated `rtt` is on a lossy path.

### The kernel's network counters: `nstat`

`nstat` reads the cumulative SNMP-style counters in `/proc/net/snmp` and `/proc/net/netstat`
(per network namespace, so a container or pod has its own):

```bash
nstat -az | grep -E 'TcpRetransSegs|TcpExtTCPTimeouts|ListenOverflows|ListenDrops|TCPSynRetrans|TcpAttemptFails|TcpExtTCPAbortOnTimeout'
```

`-a` prints absolute values, `-z` includes zeros. Read twice and subtract (or run plain
`nstat` twice: it prints the change since its last run). The ones that settle arguments:

- `TcpRetransSegs`, `TcpExtTCPSynRetrans`: segments and SYNs retransmitted. Retransmits are
  latency: the first SYN retransmit costs a full second.
- `TcpExtListenOverflows`, `TcpExtListenDrops`: connection attempts dropped because an
  accept queue was full. Non-zero and climbing means some listener on this host or pod is
  not accepting.
- `TcpExtTCPTimeouts`: retransmission timeouts fired.

### Connection tracking

On a Kubernetes node every connection through a Service (kube-proxy in iptables or IPVS
mode, and NAT generally) gets an entry in the netfilter conntrack table. The table has a
maximum (`net.netfilter.nf_conntrack_max`); when it's full the kernel drops new connections
and logs `nf_conntrack: table full, dropping packet`. The symptom is random new-connection
timeouts on a host that looks idle. `conntrack -S` (per-CPU `drop` and `insert_failed`
counters) and `/proc/sys/net/netfilter/nf_conntrack_count` vs `_max` are the USE check for it.
The [e11 drill](../../00-fundamentals/drills/e11-conntrack-full/) works this case end to end.

### DNS: the latency nobody measures

Every outbound call by name starts with a lookup, and resolvers are configured to retry
slowly: glibc's default timeout is 5 seconds per attempt. Three DNS behaviours cause most of
the trouble on Kubernetes:

- **`ndots:5` and search domains.** A pod's `/etc/resolv.conf` has `options ndots:5` and
  several search domains (`<ns>.svc.cluster.local`, `svc.cluster.local`, `cluster.local`,
  plus the node's). A name with fewer than five dots is tried with every search suffix
  first. `api.example.com` becomes up to four failed queries (times two for A and AAAA)
  before the real one. Use fully qualified names with a trailing dot
  (`api.example.com.`) for external calls, or lower `ndots` in the pod's `dnsConfig`.
- **Lost UDP packets.** A dropped DNS packet costs a resolver timeout. The well-known case
  is a conntrack race when A and AAAA queries leave on the same socket at once; the
  `single-request-reopen` resolver option and NodeLocal DNSCache are the usual mitigations.
- **An overloaded or unreachable CoreDNS.** Check its latency histograms
  (`coredns_dns_request_duration_seconds`), not just whether it's up.

From inside a pod, time it directly: `time getent hosts kubernetes.default` (uses the same
resolver path as most programs; `nslookup` and `dig` bypass the search-list logic you're
trying to observe).

### strace: what a process is asking the kernel for

`strace` shows every system call a process makes, with arguments, return values and
(with `-T`) the time spent in each. For a process that's slow at low CPU, the slow syscall
is usually the answer: a `connect()` that times out, a `read()` from a socket that never
answers, a `futex()` wait on a lock, a `poll()` with a long timeout, an `openat()` that
fails 400 times down a search path.

```bash
strace -f -tt -T -p PID                      # attach to a running process and its threads
strace -f -tt -T -e trace=network -p PID     # only socket-related calls
strace -f -e trace=%file -o /tmp/trace.txt ./cmd   # file calls of a command you start
strace -c -f -p PID                          # no per-call output: a summary table on Ctrl-C
```

`-f` follows threads and children (most servers are multi-threaded: without `-f` you watch
the one thread that's doing nothing). `-tt` adds wall-clock timestamps, `-T` the time each
call took, `-c` counts calls, errors and time per syscall: the quickest overview of a
process you don't know.

What it costs, and when not to:

- strace uses `ptrace`: the traced process **stops on every system call** while strace reads
  and prints it. A syscall-heavy process can run 10 to 100 times slower. Attach briefly, filter
  with `-e`, prefer `-c` for overview, and detach (Ctrl-C) as soon as you have the answer. On
  a busy production service, prefer the eBPF tools in l06, which summarise in the kernel
  without stopping the process.
- Attaching needs permission. Ubuntu and many distributions set Yama
  `kernel.yama.ptrace_scope=1`: you can trace your own children, but attaching to an existing
  process needs root or `CAP_SYS_PTRACE`. In a container, `docker exec` into a container that
  has that capability, or run a debug container in the target's PID namespace with
  `--cap-add SYS_PTRACE` (on Kubernetes, `kubectl debug --profile=general`, which shares the
  target container's process namespace).

### `/proc/<pid>/`: ask the kernel directly

Everything `ps`, `top`, `lsof` and `ss -p` show comes from here, and you can read it with
`cat` when none of them are installed:

| File | What it answers |
|---|---|
| `status` | `State:` (R running, S sleeping, D uninterruptible, Z zombie), `Threads:`, memory (`VmRSS`), `voluntary_ctxt_switches` |
| `wchan` | the kernel function a sleeping task is waiting in (`do_epoll_wait`, `futex_wait_queue`, `inet_csk_accept`, `do_sys_poll`) |
| `stack` (root) | the whole kernel stack of the task: what it's blocked on, down to the driver |
| `fd/`, `fdinfo/` | open files and sockets (`socket:[12345]` inode numbers match `ss -e`'s `ino:`), file offsets and flags |
| `limits` | the process's actual `ulimit`s (open files, processes) as applied, not as configured |
| `cgroup` | which cgroup it's in: the path to its `cpu.stat`, `memory.events` (l01-l03) |
| `net/tcp`, `net/tcp6` | the socket table of the process's network namespace, in hex (what `ss` decodes for you) |
| `io`, `schedstat`, `sched` | I/O bytes (l04), run-queue wait (l02), scheduler details |
| `environ`, `cmdline` | the environment and arguments it actually started with (NUL-separated: `tr '\0' '\n'`) |
| `task/<tid>/` | the same, per thread |

A process in state `S` with `wchan` showing a poll or epoll wait is waiting for an event; one
in `D` is stuck in the kernel (often storage) and can't even be killed until that returns.

## Try it

A syscall summary of a command you start (no special permission needed for your own child):

```bash
strace -c -f ls -R /usr/share/doc > /dev/null
```

The table shows which calls dominate (`getdents64`, `openat`, `newfstatat`, `write`) and how
many returned errors.

Wall-clock timing of each call, on a small example:

```bash
strace -tt -T -e trace=openat,read,write cat /etc/hostname
```

The cost of tracing, measured. `dd` with 1-byte blocks makes two system calls per byte:

```bash
time dd if=/dev/zero of=/dev/null bs=1 count=200000 2>/dev/null
time strace -o /dev/null dd if=/dev/zero of=/dev/null bs=1 count=200000 2>/dev/null
```

Expect the traced run to be tens of times slower. That's what you do to a production
process when you attach strace to it.

Sockets and counters on your machine:

```bash
ss -s
ss -ltn
ss -tin state established | head -20
nstat -az | grep -E 'TcpRetransSegs|ListenOverflows|ListenDrops|TCPSynRetrans'
```

A listener that never accepts, and what it looks like (Python, on 127.0.0.1, stops by itself
after 20 seconds):

```bash
python3 -c '
import socket, time
s = socket.socket(); s.bind(("127.0.0.1", 18599)); s.listen(1)
time.sleep(20)' &
sleep 1
nstat -az TcpExtListenOverflows     # note the value before
for i in 1 2 3 4 5 6; do timeout 3 bash -c 'exec 3<>/dev/tcp/127.0.0.1/18599' & done; sleep 2.5
ss -ltn 'sport = :18599'            # Recv-Q is above Send-Q: the accept queue is full
nstat -az TcpExtListenOverflows     # higher: the extra attempts (and their retries) were dropped
```

What a pod's resolver does with a short name (on the `practice` cluster):

```bash
kubectl --context k3d-practice run dns-demo --rm -i --restart=Never --image=busybox:1.37 -- \
  cat /etc/resolv.conf
```

`search` lists three cluster domains, and `options ndots:5`.

`/proc` on a process that's waiting:

```bash
sleep 300 & pid=$!
grep -E '^(State|Threads|voluntary)' /proc/$pid/status
cat /proc/$pid/wchan; echo
ls -l /proc/$pid/fd
grep -E 'open files|processes' /proc/$pid/limits
kill $pid
```

## Common mistakes

- **Attaching strace to a busy production process for minutes.** It runs much slower while
  traced. Be quick, filter, or use eBPF tools.
- **Forgetting `-f`** on a multi-threaded server and watching the one idle thread.
- **Reading `Recv-Q` on a listener as bytes.** On a listening socket it's queued connections.
- **Masking a dead dependency with a shorter timeout.** Latency improves; every request still
  pays to try the dead backend, and its listen queue keeps overflowing.
- **Testing DNS with `dig` or `nslookup`** and concluding it's fast, when the application's
  resolver walks the search list with `ndots:5`.
- **Blaming the network without the counters.** Bring `TcpRetransSegs`, `ListenOverflows`
  and conntrack drops, before and after.

## AWS ↔ GCP

| Concern | GCP | AWS |
|---|---|---|
| Cluster DNS cache | NodeLocal DNSCache add-on; Cloud DNS for GKE as the cluster DNS provider | NodeLocal DNSCache on EKS; CoreDNS add-on |
| Packet-level visibility | VPC Flow Logs; GKE Dataplane V2 (Cilium-based) network policy logging and observability | VPC Flow Logs; VPC Traffic Mirroring |
| Connection tracking pressure | GKE nodes: conntrack table sized by node; Dataplane V2 uses eBPF maps instead of iptables for Services | EKS: kube-proxy in iptables or IPVS mode, conntrack limits per node |
| Debug containers with ptrace | `kubectl debug` with a profile that grants `SYS_PTRACE`; Autopilot restricts privileged debugging | `kubectl debug`; Fargate disallows `SYS_PTRACE` |

## Check yourself

1. `ss -ltn` shows a listener with `Recv-Q 129` and `Send-Q 128`. What's happening to new
   connections, and where do you look next?
2. A request to `payments.example.com` from a pod takes 10 seconds about once a minute and
   20 ms otherwise. Name two DNS-related mechanisms that produce that pattern.
3. Why is `strace -c -p PID` usually a better first move than `strace -p PID` on an unknown
   process? What does it cost the process either way?
4. A process is at 0% CPU and requests to it hang. `cat /proc/PID/wchan` says
   `futex_wait_queue`. What kind of wait is that, and what would you check?
5. Which counter tells you a listener somewhere on the host is dropping connection attempts,
   and which tells you a lossy path?
6. You can't `strace -p` a process on your Ubuntu laptop although it runs as your user. Why,
   and what are the options?

<details>
<summary>Answers</summary>

1. The accept queue is full: the kernel drops new SYNs or final ACKs, clients retry after a
   second or more and eventually time out. The application isn't accepting: look at its
   threads and what they're blocked on (`strace -f`, `/proc/PID/task/*/wchan`), its event
   loop, its worker pool, and `nstat` `TcpExtListenOverflows` climbing.
2. A lost DNS packet (or a conntrack race between A and AAAA queries) costing a 5-second
   resolver timeout, twice; search-list expansion with `ndots:5` where one of the suffixed
   queries goes to a slow or unreachable server; an overloaded CoreDNS replica.
3. `-c` gives a compact table of which calls dominate, their errors and time, without
   printing every call, so it's both readable and a bit lighter. Both stop the process on
   every syscall (ptrace), so either slows it down while attached; keep it short.
4. A user-space lock or condition-variable wait: the thread is blocked on a futex. Check
   the other threads (one holds the lock, maybe blocked on I/O or another lock), a thread dump
   from the runtime, and `strace -f` for which thread wakes whom.
5. `TcpExtListenOverflows` / `TcpExtListenDrops` for listeners; `TcpRetransSegs`,
   `TcpExtTCPSynRetrans` and per-connection `retrans:` in `ss -i` for a lossy path.
6. Yama `ptrace_scope=1`: only a process's ancestors (or root, or `CAP_SYS_PTRACE`) may
   attach. Start the program under strace instead of attaching, use root on a machine where
   that's acceptable, or trace from a container or debug container granted `SYS_PTRACE`.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a quotes service on 127.0.0.1 takes 400 ms for
every request, at almost no CPU, and its logs say nothing. Find what it waits on with
`strace` and `ss`, prove it with the kernel's counters, and fix its configuration so it's
fast without hiding the problem.

## Further reading

- *Systems Performance*, 2nd ed. (Brendan Gregg): ch 10 (network: TCP backlogs and
  accept queues, retransmits, `ss`, `nstat`, latency types including DNS), ch 5
  (applications: syscall analysis, off-CPU waiting), ch 4 (`/proc`, ptrace-based tools and
  their overhead), ch 11 (conntrack and container networking).
- Man pages: `ss(8)`, `nstat(8)`, `strace(1)`, `proc(5)` (and `proc_pid_wchan(5)`,
  `proc_pid_fd(5)` on newer systems), `resolv.conf(5)` (`ndots`, `timeout`, `attempts`),
  `listen(2)`, `ptrace(2)`.
- Kernel docs: [Yama](https://docs.kernel.org/admin-guide/LSM/Yama.html) (`ptrace_scope`),
  [ip-sysctl](https://docs.kernel.org/networking/ip-sysctl.html) (`somaxconn`,
  `tcp_max_syn_backlog`).
- Kubernetes: [DNS for Services and Pods](https://kubernetes.io/docs/concepts/services-networking/dns-pod-service/)
  (`dnsConfig`, `ndots`), [Debugging DNS resolution](https://kubernetes.io/docs/tasks/administer-cluster/dns-debugging-resolution/),
  [kubectl debug](https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/).
- GKE: [NodeLocal DNSCache](https://cloud.google.com/kubernetes-engine/docs/how-to/nodelocal-dns-cache),
  [Cloud DNS for GKE](https://cloud.google.com/kubernetes-engine/docs/how-to/cloud-dns).
