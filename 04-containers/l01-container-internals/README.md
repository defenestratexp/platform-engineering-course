# l01 Container internals: the runtime chain, namespaces, cgroups v2, overlayfs, PID 1

By the end you can take any running container and, from the host, find its process, its
namespaces, its cgroup and its limits, the layers its root filesystem is built from, and
the signals its PID 1 will and won't act on; name each component between `docker run` and
your process; and read an exit code (125, 126, 127, 137, 143) as a diagnosis.

[00 f04](../../00-fundamentals/f04-containers/) introduced images, the namespace table,
cgroup basics and PID 1. This lesson goes underneath: where each of those lives on a Linux
host, and how to look at it directly when `docker logs` has nothing to say.

## Why it matters on a platform team

The tickets that reach a platform team are the ones the application team couldn't explain
from inside the container: "it gets killed with no error", "rollouts take 30 seconds per
pod", "the node ran out of PIDs", "it worked under Docker but not on the cluster". Each one
is answered on the node, with `/proc`, `/sys/fs/cgroup` and the runtime's state, and the
same knowledge carries straight over to Kubernetes, because the kubelet drives the same
containerd and runc that Docker does.

## Concepts

### From `docker run` to a process: who does what

`docker run` passes through four programs before your code runs:

1. **`docker` (the CLI)** turns flags into a JSON request to the daemon's REST API, over
   the Unix socket `/var/run/docker.sock`.
2. **`dockerd`** owns the Docker-level objects: names, networks, volumes, port publishing,
   builds, logging drivers. It asks containerd to create and start the container.
3. **`containerd`** owns images (pull, unpack into snapshots) and container lifecycles. For
   each container it starts a **shim** process, `containerd-shim-runc-v2`.
4. The shim calls **`runc`**, the low-level runtime. runc reads an **OCI bundle** (a root
   filesystem plus a `config.json` describing namespaces, cgroup limits, mounts,
   capabilities, the user and the command), creates the namespaces and cgroup, applies the
   seccomp and AppArmor profiles, and `exec`s your process. Then runc **exits**.

The shim stays behind as your process's parent. It holds the container's stdio, collects its
exit status, and lets `dockerd` and `containerd` restart (for an upgrade, say) without
killing running containers. On the host, `ps` shows your PID 1's parent as
`containerd-shim`, not `dockerd`.

Kubernetes uses the same bottom half. The kubelet speaks the **Container Runtime Interface
(CRI)**, a gRPC API, to containerd (or CRI-O) directly; there is no `dockerd` on a modern
node. So a container that misbehaves under Docker usually misbehaves the same way in a pod,
and the node-side debugging in this lesson works on both.

### The two OCI specifications

The Open Container Initiative (OCI) publishes the standards that let these pieces come from
different vendors:

- The **image spec** says what a registry stores. An **image index** (optional) lists one
  **manifest** per platform (`linux/amd64`, `linux/arm64`). A manifest points, by digest, at
  one **config** blob (the JSON with `Env`, `Entrypoint`, `User`, the history and the list
  of layer diff IDs) and an ordered list of **layer** blobs (tar archives, usually gzip or
  zstd compressed). Every reference is a SHA-256 digest, so changing one byte anywhere
  changes every digest above it.
- The **runtime spec** says what a runtime receives: the bundle described above. It knows
  nothing about registries or layers; by the time runc runs, the layers have been unpacked
  and mounted into one root filesystem.

The **distribution spec** (the registry HTTP API) completes the set. In practice: images are
portable between Docker, containerd, Podman and every cloud registry because of the image
spec; runc, crun, gVisor (`runsc`) and Kata Containers are interchangeable because of the
runtime spec.

### Namespaces, seen from the host

f04 listed the namespace types. On the host, each namespace a process belongs to is a
symbolic link under `/proc/<pid>/ns/`, named by type and inode number:
`net -> 'net:[4026533769]'`. Two processes are in the same namespace exactly when the
numbers match. `lsns -p <pid>` lists them all.

Three facts that come out of looking:

- **Docker does not use a user namespace by default.** `lsns` shows the container's `user`
  namespace is the host's own. UID 0 in the container is UID 0 on the host, limited only by
  capabilities, seccomp and AppArmor. User namespace remapping and rootless mode change this;
  [l04](../l04-debugging-and-runtime-security/) covers both.
- **Namespaces can be shared on purpose.** `--pid host`, `--network host`, or
  `--network container:<name>` put a new container into an existing namespace instead of a
  fresh one. That is how a Kubernetes pod works (every container joins the namespaces held by
  the pod's `pause` container), and it is how you debug an image with no shell (l04).
- **`nsenter` enters a namespace without Docker.** `nsenter -t <pid> -n ip addr` runs the
  *host's* `ip` binary inside the container's network namespace. It needs root on the host,
  and it works when the image has no tools at all.

### cgroups v2: finding a container's limits

On a cgroup v2 host (all current distributions), `/proc/<pid>/cgroup` holds a single line,
`0::<path>`. The cgroup is the directory `/sys/fs/cgroup<path>`. With Docker's default
systemd cgroup driver the path is `/system.slice/docker-<container-id>.scope`; under
Kubernetes it sits below `kubepods.slice`.

The files worth knowing:

| File | Meaning |
|---|---|
| `memory.max` | the hard limit in bytes, or `max`. Set by `--memory`. |
| `memory.current` | what the group is using now, page cache included |
| `memory.swap.max` | swap the group may use. Docker sets `--memory-swap` minus `--memory` here; `--memory-swap` equal to `--memory` writes `0`. |
| `memory.events` | counters: `high`, `max` (times the limit was hit), `oom`, `oom_kill` |
| `cpu.max` | `<quota> <period>` in microseconds; `--cpus 0.5` writes `50000 100000` |
| `cpu.stat` | `nr_throttled` and `throttled_usec` tell you whether a CPU limit is biting |
| `pids.max`, `pids.current` | the process count cap (`--pids-limit`) and usage |

How an out-of-memory kill plays out: the group reaches `memory.max`, the kernel tries to
reclaim page cache, fails, and the OOM killer sends `SIGKILL` to the process in the group
with the highest score (roughly, the biggest). `memory.events` counts it, and Docker sets
`State.OOMKilled`. Two details trip people up:

- If the victim is **PID 1**, the container exits with 137. If it is a **child** (a worker
  process, or something you started with `docker exec`), the container keeps running, yet
  `OOMKilled` is already `true`. Read it as "an OOM kill happened in this container", not
  "this is why it exited".
- The cgroup directory is **deleted when the container exits**. For a dead container,
  `docker inspect` (`HostConfig.Memory`, `State.OOMKilled`, `State.ExitCode`) is what's left.
  In Kubernetes the equivalent is the container's `lastState.terminated.reason: OOMKilled`.

### overlayfs: how layers become one filesystem

An overlay mount combines directories into one view:

- **`lowerdir`**: one or more read-only directories, the image's layers, highest first;
- **`upperdir`**: the container's writable layer;
- **`workdir`**: scratch space overlayfs needs on the same filesystem as `upperdir`;
- the **merged** directory is what the container sees as `/`.

Reading a file finds the highest layer that has it. Writing to a file from a lower layer
**copies it up** into `upperdir` first (the whole file, even to change one byte, which is why
a database in the writable layer is slow). Deleting a lower-layer file creates a **whiteout**
in `upperdir`: a character device with device number 0/0 that hides the name. A directory
replaced wholesale gets an **opaque** marker instead. That is exactly what `docker diff`
reports as `A`, `C` and `D`, and what an image layer tar records when a `RUN rm` happens.

You can read the mount from the host: the line for `/` in `/proc/<pid>/mountinfo` shows
`overlay` with its `lowerdir=` and `upperdir=`. With Docker's classic storage the
directories are under `/var/lib/docker/overlay2/`; with the containerd image store (the
default for new Docker installs since 29.0) they are containerd snapshots under
`/var/lib/containerd/`. `docker info` names the storage driver. Volumes and bind mounts are
separate mounts on top of the overlay, so writes to them skip copy-up entirely.

### PID 1, signals and zombies, one level down

f04 gave the rule: inside its namespace, PID 1 only receives signals it has a handler for.
Here is how to check that from the host. `/proc/<pid>/status` has three bit masks:

```
SigBlk: 0000000000000000    blocked for now
SigIgn: 0000000000000004    explicitly ignored
SigCgt: 0000000000014002    a handler is installed ("caught")
```

Bit *n*-1 stands for signal *n*. `0x14002` has bits 1, 14 and 16 set: signals 2, 15 and 17,
that is `SIGINT`, `SIGTERM` and `SIGCHLD`. That process will act on `docker stop`. A PID 1
whose `SigCgt` lacks bit 14 (`0x4000`) and whose `STOPSIGNAL` is the default will sit out
the whole grace period and die by `SIGKILL`.

Common ways to end up with the wrong PID 1:

- **A wrapper script that doesn't `exec`.** The shell runs the program as a child and waits.
  The shell is PID 1; a `/bin/sh` that hasn't set a `trap` has no `SIGTERM` handler, so the
  signal is dropped, and the child never hears it even though *it* has a handler.
- **A shell-form `CMD` or `ENTRYPOINT`** with anything more than one simple command.
- **A runtime with no handler of its own.** Python, Node and many others leave `SIGTERM` at
  the default action. That works when they are not PID 1, and silently doesn't when they are.

**Zombies.** When a process exits, the kernel keeps a small entry (its PID and exit status)
until the parent calls `wait()`. Until then it is a **zombie**, state `Z`, shown as
`<defunct>`. If the parent itself has exited, the child is **reparented** to the nearest
ancestor marked as a *child subreaper*, or else to PID 1 of its PID namespace, which is
expected to wait for it. Most application programs never call `wait()` for children they
didn't start, so in a container where the app is PID 1, every orphan that exits stays a
zombie. Zombies use no memory or CPU, but each holds a PID: enough of them and `pids.max`
(or the node's PID space) runs out and `fork` starts failing with `Resource temporarily
unavailable`.

Note that a zombie has already left its cgroup, so `docker top` and `pids.current` don't
show it; `ps` on the host, looking at the children of the container's PID 1, does.

The cure is an **init** as PID 1: a small program that starts your app as its child,
forwards the signals it receives to it, and waits for every child, adopted ones included.
`tini` is the common one (Docker's `--init` flag injects it as `docker-init`); `dumb-init`
is another. Kubernetes has no `--init`, so put the init in the image, or set
`shareProcessNamespace: true` on the pod, which makes the `pause` container PID 1 and the
reaper. With tini, your app is no longer PID 1, so default signal actions apply to it again.

### Exit codes as a diagnosis

| Code | Meaning | Where to look next |
|---|---|---|
| 0 | the main process exited normally | for a service that should stay up: why did it decide to stop? |
| 1, 2, ... | the application's own error | `docker logs` |
| 125 | `docker run` itself failed (bad flag, name in use, daemon error) | the CLI's error message |
| 126 | the command exists but can't be executed (no execute bit, a directory, wrong format) | the image's file permissions |
| 127 | the command wasn't found | `PATH`, a typo, or a missing dynamic loader (f04) |
| 128 + *n* | killed by signal *n* | which signal, and who sent it |
| 130 | `SIGINT` (2) | someone pressed Ctrl+C on an attached container |
| 137 | `SIGKILL` (9) | `State.OOMKilled`; or `docker stop`/`kill` after the grace period; or `docker kill` |
| 139 | `SIGSEGV` (11) | a crash in native code; often a libc mismatch |
| 143 | `SIGTERM` (15) | the process died *from* the signal's default action, which means it stopped promptly but had no handler to clean up (typical under tini) |

137 is ambiguous on its own. `OOMKilled: true` points at memory. A stop that took exactly
the grace period points at an ignored `SIGTERM`. Neither, and someone ran `docker kill`.

## Try it

You need Docker on Linux (Docker Desktop hides the host in a VM: the `/proc` and
`/sys/fs/cgroup` steps won't match) and `sudo` for the namespace steps.

```bash
docker pull alpine:3.22

# 1. The chain: the container's PID 1 and its parent on the host.
docker run -d --name course-m04-demo alpine:3.22 sleep 600
pid=$(docker inspect -f '{{.State.Pid}}' course-m04-demo)
ps -o pid,ppid,comm -p "$pid,$(ps -o ppid= -p "$pid")"     # sleep, and containerd-shim

# 2. Namespaces: compare with your own shell's, enter one with host tools.
sudo lsns -p "$pid"                        # note the user namespace is the host's
sudo nsenter -t "$pid" -u hostname         # the container ID
sudo nsenter -t "$pid" -n ip -br addr      # eth0 on 172.17.x.x, the host's ip binary

# 3. The root filesystem: overlay, lowerdir and upperdir.
grep ' / ' /proc/"$pid"/mountinfo
docker rm -f course-m04-demo
```

```bash
# 4. cgroup v2 files, and an OOM kill that doesn't stop the container.
docker run -d --name course-m04-demo --memory 32m --memory-swap 32m alpine:3.22 sleep 600
pid=$(docker inspect -f '{{.State.Pid}}' course-m04-demo)
cg=/sys/fs/cgroup$(cut -d: -f3 /proc/"$pid"/cgroup)
cat "$cg/memory.max" "$cg/memory.swap.max"     # 33554432 and 0
docker exec course-m04-demo sh -c 'tail /dev/zero'; echo "exec exit: $?"   # 137
grep oom "$cg/memory.events"                                               # oom_kill 1
docker inspect -f '{{.State.Status}} OOMKilled={{.State.OOMKilled}}' course-m04-demo
#   running OOMKilled=true: the victim was the exec'd tail, not PID 1
docker rm -f course-m04-demo
```

```bash
# 5. A whiteout, as docker diff reports it.
docker run --name course-m04-demo alpine:3.22 rm /etc/motd
docker diff course-m04-demo        # C /etc, D /etc/motd
docker rm course-m04-demo

# 6. Reading signal masks: a shell with a trap.
docker run -d --name course-m04-demo alpine:3.22 sh -c 'trap "exit 0" TERM; while :; do sleep 1; done'
grep -E 'Sig(Ign|Cgt)' /proc/$(docker inspect -f '{{.State.Pid}}' course-m04-demo)/status
time docker stop course-m04-demo                  # about a second: the trap runs
docker inspect -f '{{.State.ExitCode}}' course-m04-demo   # 0
docker rm course-m04-demo
```

```bash
# 7. A zombie, and the same thing under an init.
docker run -d --name course-m04-demo alpine:3.22 sh -c 'sleep 1 & exec sleep 600'
sleep 2; ps -o pid,stat,comm --ppid $(docker inspect -f '{{.State.Pid}}' course-m04-demo)
#   Z sleep: the short sleep exited, and PID 1 (the long sleep) never waits
docker top course-m04-demo                        # the zombie isn't listed
docker rm -f course-m04-demo
docker run -d --name course-m04-demo --init alpine:3.22 sh -c 'sleep 1 & exec sleep 600'
sleep 2; docker top course-m04-demo -o pid,ppid,stat,comm   # docker-init is PID 1, no zombie
docker stop course-m04-demo >/dev/null; docker inspect -f '{{.State.ExitCode}}' course-m04-demo
#   143: tini forwarded SIGTERM, and sleep died of it
docker rm course-m04-demo

# 8. Exit codes from docker run itself.
docker run --rm alpine:3.22 nosuchcmd;   echo $?   # 127
docker run --rm alpine:3.22 /etc/passwd; echo $?   # 126
docker run --rm --nosuchflag alpine:3.22; echo $?  # 125
```

## Common mistakes

- **Reading `OOMKilled: true` as "PID 1 ran out of memory".** It means an OOM kill happened
  somewhere in the container's cgroup. Check the exit code too.
- **Looking for a dead container's cgroup.** It's gone. Use `docker inspect`, or catch it
  while it runs.
- **Trusting `docker top` to show zombies.** It lists the cgroup's members, and a zombie has
  left the cgroup. Use `ps --ppid <host pid of PID 1>` on the host.
- **Adding a `SIGTERM` handler to the app but launching it from a wrapper script without
  `exec`.** The handler never runs; the shell is PID 1.
- **Fixing slow stops with `--init` on the laptop.** It works under `docker run` and not in
  Kubernetes, which has no such flag. Fix the image.
- **`nsenter` without root:** `nsenter: reassociate to namespace 'ns/net' failed:
  Operation not permitted`. Entering namespaces needs `CAP_SYS_ADMIN` on the host.
- **Assuming the container's root is unprivileged.** Without a user namespace it is the
  host's UID 0, minus some capabilities.
- **Big files in the writable layer.** Every modification copies the file up whole. Put
  databases and caches on a volume.

## AWS ↔ GCP

| Concept | AWS | GCP |
|---|---|---|
| Node container runtime | EKS: containerd + runc | GKE: containerd + runc |
| Stronger isolation runtime | Fargate (each pod in a Firecracker micro-VM) | GKE Sandbox (gVisor, `runtimeClassName: gvisor`) |
| Seeing an OOM kill | `lastState.terminated.reason: OOMKilled`; Container Insights | the same, plus Cloud Logging's kernel OOM events |
| Node-level debugging | SSM Session Manager onto the node, `crictl` | `gcloud compute ssh` onto the node, `crictl`, or toolbox on COS |

`crictl` is the CRI equivalent of the `docker` CLI on a Kubernetes node: `crictl ps`,
`crictl inspect <id>` (with the host PID), `crictl logs`.

## Check yourself

1. Name the processes involved in starting a container under Docker, from the CLI to your
   program. Which of them are still running once the container is up?
2. How do you prove from the host that two containers share a network namespace?
3. A container has `OOMKilled: true` but `Status: running`. How?
4. `SigCgt: 0000000000000002` for a container's PID 1. What happens on `docker stop`?
5. Why do zombies pile up when a Python web app is PID 1 and shells out to scripts that
   background work? What fixes it in an image that will run on Kubernetes?
6. Exit 126, 127, 137 and 143: one cause for each.

<details>
<summary>Answers</summary>

1. `docker` → `dockerd` → `containerd` → `containerd-shim-runc-v2` → `runc` → your process.
   The CLI exits once the request is made (with `-d`), runc exits after starting the
   process; `dockerd`, `containerd`, the shim and your process keep running.
2. `readlink /proc/<pid1>/ns/net` and `readlink /proc/<pid2>/ns/net` (as root) return the
   same `net:[inode]`; `lsns -t net` lists both PIDs under one namespace.
3. The OOM killer killed a child process in the container's cgroup (a worker, or something
   run with `docker exec`), not PID 1. `memory.events` shows `oom_kill` incremented.
4. Only bit 1 (signal 2, `SIGINT`) is caught. `SIGTERM` is not, so PID 1 ignores it; after
   the grace period Docker sends `SIGKILL` and the container exits 137.
5. The scripts' backgrounded children are orphaned when the shell exits, get reparented to
   PID 1, and the app never `wait()`s for them. Put an init (tini, dumb-init) in the image as
   the entrypoint, or have the app reap with `waitpid(-1, ...)`; `shareProcessNamespace` is
   the pod-level alternative.
6. 126: the file isn't executable (or is a directory). 127: command not found (or its
   loader is missing). 137: `SIGKILL`, from the OOM killer or the end of the stop grace
   period. 143: died of `SIGTERM` with no handler, for example under tini.

</details>

## The challenge

[challenge/README.md](challenge/README.md): three services on one host, three different
symptoms: a gateway that takes ten seconds to stop, a batch job that dies with nothing in
its logs, and a spooler whose process table keeps growing. Diagnose all three from the host
and record what you find, then fix the gateway's and the spooler's images so they stop in
under two seconds and leave no zombies.

## Further reading

- *The Ultimate Docker Container Book*, 4th ed. (Gabriel N. Schenker): ch. 3 "Mastering
  Containers" (lifecycle, `stop` and the grace period, namespaces and cgroups, the
  runtime stack) and ch. 4 "Creating and Managing Container Images" (layers, copy-on-write,
  exec vs shell form).
- OCI: [Image spec](https://github.com/opencontainers/image-spec/blob/main/spec.md),
  [Runtime spec](https://github.com/opencontainers/runtime-spec/blob/main/spec.md),
  [runc](https://github.com/opencontainers/runc).
- Kernel docs: [Control Group v2](https://docs.kernel.org/admin-guide/cgroup-v2.html)
  (memory, cpu and pids controllers, `memory.events`),
  [Overlay filesystem](https://docs.kernel.org/filesystems/overlayfs.html) (whiteouts,
  opaque directories, copy-up).
- Man pages: `namespaces(7)`, `pid_namespaces(7)` (signals to init, reparenting),
  `cgroups(7)`, `lsns(8)`, `nsenter(1)`, `proc_pid_status(5)`, `prctl(2)`
  (`PR_SET_CHILD_SUBREAPER`).
- Docker docs: [Run containers with an init](https://docs.docker.com/reference/cli/docker/container/run/#init),
  [Resource constraints](https://docs.docker.com/engine/containers/resource_constraints/),
  [containerd image store](https://docs.docker.com/engine/storage/containerd/).
- [tini](https://github.com/krallin/tini) README (why an init, subreaping, `-g`).
- Kubernetes: [Share process namespace between containers in a pod](https://kubernetes.io/docs/tasks/configure-pod-container/share-process-namespace/),
  [crictl](https://kubernetes.io/docs/tasks/debug/debug-cluster/crictl/).
