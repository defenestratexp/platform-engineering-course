# l04 Debugging and runtime security: tools-free images, capabilities, seccomp, the socket

By the end you can investigate a container that has no shell and no tools, from a debug
container that shares its namespaces, and then relaunch it with a runtime profile a security
review accepts: no capabilities, no privilege escalation, a read-only root, resource limits,
a non-root user, and no Docker socket in sight.

This builds on [l01](../l01-container-internals/) (namespaces, `/proc`, PID 1) and
[l03](../l03-networking-and-storage/) (read-only roots, mounts). The Kubernetes side of the
same controls, Pod Security `restricted`, is
[11 l04](../../11-devsecops/l04-hardening-clusters-and-workloads/); this lesson is what those
fields actually do to a process.

## Why it matters on a platform team

Minimal images are now the norm, which means the first thing an engineer tries in an
incident, `docker exec -it ... sh`, fails. Someone on the platform team has to know the
other ways in. The same team writes the runtime defaults: which capabilities every workload
gets, whether privilege escalation is possible, who may touch the container runtime's
socket. Get those wrong and one compromised container is a compromised host.

## Concepts

### The everyday tools, used well

| Command | Use it for |
|---|---|
| `docker logs --since 10m --timestamps <c>` | what the process said; `-f` to follow, `--tail 50` to limit |
| `docker inspect -f '<template>' <c>` | exact config and state: `{{.State.ExitCode}}`, `{{json .HostConfig}}`, `{{.Config.Env}}` |
| `docker events --filter container=<c>` | the lifecycle as it happens: `start`, `die` (with `exitCode`), `oom`, `kill`, `health_status` |
| `docker stats --no-stream` | live CPU, memory against the limit, PIDs |
| `docker top <c> -o pid,user,args` | processes, with host PIDs |
| `docker diff <c>` | what changed in the writable layer |
| `docker cp <c>:/path .` | copy a file out, even from an image with no tools (it works on stopped containers too) |
| `docker exec -it <c> sh` | a shell inside, **if the image has one** |

`docker exec` starts a new process inside the container's namespaces, with the container's
user, capabilities and seccomp profile, and it can only run binaries that exist in the
container's filesystem. On distroless or `scratch` images there are none worth having.

### Debugging an image with no tools

The principle from l01: a namespace is a kernel object, and other processes can join it.
Bring your own tools in a second container that joins the target's namespaces:

```bash
docker run --rm -it --pid container:app --network container:app alpine:3.22 sh
```

- `--pid container:app` puts the debug shell in the target's **PID namespace**: `ps` shows
  the app as PID 1, and `/proc/1/...` is the app's view of itself.
- `--network container:app` joins its **network namespace**: `netstat -ltn` lists what the
  app listens on, `wget -qO- localhost:8080` reaches it from the inside, and DNS resolves the
  way the app resolves.

Through `/proc/1` you can read most of what you need:

| Path | Tells you |
|---|---|
| `/proc/1/cmdline`, `/proc/1/environ` | the command and environment (NUL-separated; `tr '\0' '\n'`) |
| `/proc/1/status` | `Uid`/`Gid`, `CapEff` (effective capabilities), `NoNewPrivs`, `Seccomp` |
| `/proc/1/fd/` | open files: links to paths, sockets and pipes |
| `/proc/1/root/` | the app's root filesystem, so you can read its config files |
| `/proc/1/net/tcp` | its sockets (also what `netstat` reads) |
| `/proc/1/limits`, `/proc/1/cgroup` | rlimits and the cgroup |

**Why `Permission denied`?** Reading `fd/`, `root/` and `environ` of another process is a
*ptrace access check*. The kernel allows it when the two processes have the same UID **and**
the target's permitted capabilities are a subset of yours; otherwise the reader needs
`CAP_SYS_PTRACE`. So a default debug container can read a root app with default
capabilities, but not one running as another UID or with an extra capability. Add
`--cap-add SYS_PTRACE` to the **debug** container (never to the app). `/proc/1/status` and
`cmdline` stay readable either way.

Other routes in:

- **`nsenter`** from the host (l01): `sudo nsenter -t <host-pid> -n netstat -ltn` runs the
  host's binary in the container's network namespace. `-m` enters the mount namespace too,
  but then only the container's binaries exist.
- **Debug image variants.** distroless publishes `:debug` tags with a BusyBox shell; useful
  in development, wrong to ship.
- **Kubernetes ephemeral containers.** `kubectl debug -it <pod> --image=busybox:1.37
  --target=<container>` adds a temporary container to a running pod, sharing the target
  container's PID namespace (the pod's network namespace is always shared). `kubectl debug
  node/<name> -it --image=...` gives you a pod with the node's root filesystem at `/host`.

### A classic: deleted but still open

When a process deletes a file it still has open, the name disappears but the data stays
until the last descriptor is closed. `du` can't find it; `df` still counts it. In a container
that means a writable layer or a `tmpfs` (which is memory, counted against the cgroup) that
keeps growing with nothing visible. Find it with `ls -l /proc/<pid>/fd | grep deleted`, or
across processes `find /proc/*/fd -lname '*(deleted)'`. Restarting the process frees the
space; `: > /proc/<pid>/fd/<n>` truncates it without a restart. Log rotation that deletes
files the app keeps open is the usual cause.

### Capabilities

Linux splits root's power into about 40 **capabilities**: `CAP_CHOWN`, `CAP_NET_ADMIN`
(change interfaces, routes, firewall), `CAP_SYS_ADMIN` (mount, and a long list of other
things: "the new root"), `CAP_SYS_PTRACE`, `CAP_NET_RAW` (raw sockets, so spoofed packets
and ARP tricks), and so on. A process has several sets; the one that counts for a permission
check is the **effective** set (`CapEff` in `/proc/<pid>/status`, a hex bit mask where bit
*n* is capability number *n* from `capabilities(7)`).

Docker gives a container's root process 14 capabilities by default: `CHOWN`,
`DAC_OVERRIDE`, `FOWNER`, `FSETID`, `KILL`, `SETGID`, `SETUID`, `SETPCAP`,
`NET_BIND_SERVICE`, `NET_RAW`, `SYS_CHROOT`, `MKNOD`, `AUDIT_WRITE`, `SETFCAP`, which is
`CapEff: 00000000a80425fb`. `--cap-add` adds to that, `--cap-drop` removes, and
`--cap-drop ALL` empties it; add back only what the program demonstrably needs.

Two things to know:

- **A non-root process gets an empty effective set** regardless of `--cap-add`: Docker
  puts the capabilities in the bounding set, but the kernel doesn't grant them to a non-root
  UID (Docker doesn't use *ambient* capabilities). `--cap-drop ALL` still matters for
  non-root processes because it empties the bounding set, so a setuid binary or a file
  capability can't hand them back.
- **Low ports don't need `NET_BIND_SERVICE` in Docker.** Docker sets
  `net.ipv4.ip_unprivileged_port_start=0` in each container's network namespace, so a
  non-root process can bind port 80. (Kubernetes runtimes don't always; listening on 8080 is
  still the portable choice.)

### no-new-privileges, seccomp, AppArmor

- **`--security-opt no-new-privileges`** sets the kernel's `no_new_privs` flag on PID 1,
  inherited by every child and impossible to unset. `execve` of a setuid-root binary (`su`,
  `sudo`, a planted one) or one with file capabilities then **doesn't** raise privileges.
  `/proc/<pid>/status` shows `NoNewPrivs: 1`. Kubernetes calls it
  `allowPrivilegeEscalation: false`.
- **seccomp** filters system calls. Docker's default profile allows a few hundred common
  syscalls and refuses the dangerous rest (`mount`, `reboot`, `kexec_load`, `keyctl`,
  `unshare` of new user namespaces without `CAP_SYS_ADMIN`, and so on) with `EPERM`.
  `Seccomp: 2` in `/proc/<pid>/status` means a filter is active. It's on by default under
  Docker; in Kubernetes it is **not** unless the pod asks for `seccompProfile: RuntimeDefault`
  (or the kubelet's default is turned on). `--security-opt seccomp=unconfined` turns it off;
  that should never be in a production launch.
- **AppArmor** (on Ubuntu and Debian hosts) or **SELinux** (on RHEL-family hosts) add
  mandatory access control: Docker's `docker-default` AppArmor profile, for example, denies
  writes to sensitive parts of `/proc` and `/sys`.

`--privileged` switches all of the above off at once: every capability, every device, no
seccomp, no AppArmor. A privileged container is root on the host with extra steps.

### Limits are security controls too

`--pids-limit` stops a fork bomb (`can't fork: Resource temporarily unavailable` inside,
and nothing outside); `--memory` (with `--memory-swap` equal, so it can't swap instead) stops
one container exhausting the host; `--cpus` keeps a spinning process from starving its
neighbours; `--ulimit nofile=...` caps open files. Remember a `tmpfs` counts against the
memory limit.

### User namespaces: rootless and remapped

l01 showed that a Docker container shares the host's user namespace, so root inside is
UID 0 outside. Two ways to change that:

- **`userns-remap`** (a daemon setting, `"userns-remap": "default"` in `daemon.json`): the
  daemon creates a user `dockremap` and maps container UIDs onto a range from `/etc/subuid`,
  such as 0-65535 → 100000-165535. Root in the container is UID 100000 on the host, which
  owns nothing. Costs: files in bind mounts and volumes show up with shifted owners; some
  features (`--network host`, `--pid host`, privileged containers) need `--userns=host` to
  opt out per container.
- **Rootless mode** (rootless Docker, or Podman, which is rootless by default and has no
  daemon at all): the whole engine runs as your user inside a user namespace. Escaping the
  container lands you as your own unprivileged user. Costs: networking goes through a
  user-space stack (`slirp4netns` or `pasta`), resource limits need cgroup v2 delegation to
  the user, and binding ports below 1024 on the host needs a sysctl change.

Kubernetes supports user namespaces per pod (`hostUsers: false`) on recent versions with a
supporting runtime.

### The Docker socket is root

Whoever can write to `/var/run/docker.sock` can ask the daemon, which runs as root, to start
a container with `--privileged`, `-v /:/host` or `--pid host`. That's a root shell on the host
in one command. So:

- membership of the `docker` group is root-equivalent; treat it that way;
- **mounting the socket into a container** (CI runners building images, reverse proxies
  discovering services, monitoring agents) gives that container, and anyone who compromises
  it, root on the host;
- alternatives: a socket proxy that allows only the read-only API calls a tool needs, build
  tools that don't need a daemon (BuildKit rootless, Kaniko-style builders), and metrics from
  cAdvisor or the kubelet instead of the socket.

## Try it

You need Docker on Linux.

```bash
docker pull alpine:3.22

# 1. Capabilities by default, after --cap-drop ALL, and for a non-root user.
docker run --rm alpine:3.22 grep -E '^(CapEff|NoNewPrivs|Seccomp):' /proc/self/status
#   CapEff: 00000000a80425fb   NoNewPrivs: 0   Seccomp: 2
docker run --rm --cap-drop ALL --security-opt no-new-privileges alpine:3.22 \
    sh -c 'grep -E "^(CapEff|NoNewPrivs):" /proc/self/status; chown nobody /etc/hostname'
#   CapEff: 0000000000000000   NoNewPrivs: 1   chown: ... Operation not permitted
docker run --rm --user 1000 --cap-add NET_ADMIN alpine:3.22 grep CapEff /proc/self/status
#   all zeros: a non-root process doesn't get added capabilities
docker run --rm alpine:3.22 cat /proc/sys/net/ipv4/ip_unprivileged_port_start   # 0

# 2. seccomp and the default profile at work.
docker run --rm alpine:3.22 unshare -U true            # Operation not permitted
docker run --rm alpine:3.22 mount -t tmpfs none /mnt   # permission denied

# 3. A PID limit.
docker run --rm --pids-limit 20 alpine:3.22 sh -c 'for i in $(seq 1 40); do sleep 5 & done; wait'
#   sh: can't fork: Resource temporarily unavailable
```

```bash
# 4. Debugging from a sidecar: a deleted file that is still being written.
docker run -d --name course-m04-demo alpine:3.22 \
    sh -c 'exec 3>/tmp/big.log; rm /tmp/big.log; while :; do echo data >&3; sleep 1; done'
docker run --rm --pid container:course-m04-demo alpine:3.22 ls -l /proc/1/fd
#   3 -> /tmp/big.log (deleted)
docker run --rm --pid container:course-m04-demo alpine:3.22 cat /proc/1/root/etc/alpine-release
docker run --rm --network container:course-m04-demo alpine:3.22 netstat -ltn
#   an empty table: this container serves nothing. (On a user-defined network you would
#   also see Docker's embedded DNS listening on 127.0.0.11.)
docker rm -f course-m04-demo

# 5. The ptrace check: a target with one extra capability.
docker run -d --name course-m04-demo --cap-add NET_ADMIN alpine:3.22 sleep 600
docker run --rm --pid container:course-m04-demo alpine:3.22 ls -l /proc/1/fd    # Permission denied
docker run --rm --cap-add SYS_PTRACE --pid container:course-m04-demo alpine:3.22 ls -l /proc/1/fd
docker rm -f course-m04-demo

# 6. Watch the lifecycle.
docker events --filter container=course-m04-demo --since 5m --until 0s
```

## Common mistakes

- **Adding `SYS_PTRACE` or `--privileged` to the app** to debug it. Add capabilities to the
  debug container; the app keeps its profile.
- **`--cap-add` for a non-root process** and wondering why nothing changed. Effective
  capabilities stay empty for non-root UIDs.
- **`--cap-drop ALL` on a process that runs as root and `chown`s files at start.** It fails
  with `Operation not permitted`; usually the right fix is to run as non-root with the files
  already owned correctly, not to add `CHOWN` back.
- **`--security-opt seccomp=unconfined` to make something work.** Find the syscall
  (`strace -f`, or the audit log) and use a custom profile that allows just that one.
- **`--read-only` without the `tmpfs` the app needs.** It dies at start with `Read-only file
  system`; read the log, add the mount.
- **Mounting the Docker socket for "monitoring".** It's root on the host for that container.
- **Assuming Kubernetes applies seccomp by default.** It doesn't unless configured; set
  `seccompProfile: RuntimeDefault`.
- **`--memory` without `--memory-swap`.** The container may swap up to the same amount
  again before the OOM killer acts.

## AWS ↔ GCP

| Concept | AWS | GCP |
|---|---|---|
| Debugging a running container without a shell | ECS Exec (needs a shell or binaries in the image); `kubectl debug` on EKS | `kubectl debug` on GKE |
| Capabilities, read-only root, no-new-privileges | ECS task definition `linuxParameters.capabilities`, `readonlyRootFilesystem`; EKS `securityContext` | GKE `securityContext`; Autopilot enforces a baseline and forbids privileged pods |
| seccomp by default | EKS: set `RuntimeDefault` per pod (or via policy) | GKE Autopilot applies `RuntimeDefault` to all pods; Standard needs it set |
| Stronger isolation | Fargate (a micro-VM per pod) | GKE Sandbox (gVisor) |
| Building images in CI without the Docker socket | CodeBuild; Kaniko or BuildKit rootless on EKS | Cloud Build; Kaniko or BuildKit rootless on GKE |

## Check yourself

1. The image has no shell. Name three ways to see which ports the process listens on.
2. From a debug container sharing the app's PID namespace, `ls -l /proc/1/fd` says
   `Permission denied`. Give the two likely reasons and the fix.
3. `df` says the disk is 95% full, `du` finds a fraction of that. What do you look for?
4. What does `--cap-drop ALL` protect against for a process that already runs as non-root?
5. What does `no-new-privileges` stop, and what's its Kubernetes name?
6. Why is "add the CI runner to the `docker` group" a security decision, not a convenience?

<details>
<summary>Answers</summary>

1. A debug container with `--network container:<c>` running `netstat -ltn` or `ss -ltn`;
   `sudo nsenter -t <host-pid> -n ss -ltn` from the host; reading `/proc/1/net/tcp` (state
   `0A` is LISTEN, ports in hex) from a container sharing its PID or network namespace.
2. The app runs as a different UID than the debug container, or has a capability the debug
   container lacks; either way the ptrace access check fails. Add `--cap-add SYS_PTRACE` to
   the debug container.
3. A deleted file that a process still has open: `find /proc/*/fd -lname '*(deleted)'`
   (inside the container, or on the host for all of them). Restart the process or truncate
   through `/proc/<pid>/fd/<n>`.
4. It empties the bounding set, so the process can't regain capabilities through a setuid
   binary or file capabilities (and if something later runs it as root, it still has none).
5. It stops `execve` from granting privileges: setuid and setgid bits and file capabilities
   are ignored. Kubernetes: `allowPrivilegeEscalation: false`.
6. Access to the Docker socket lets you start a privileged container with the host's root
   filesystem mounted: it's root on the host. Anyone who compromises that runner has root.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a distroless ledger service reports not ready,
memory on its host keeps creeping up, and a security review flagged how it's launched. With
no shell in the image, find out what it's trying to reach, what is actually listening, what
file it's quietly filling and what extra privilege it has, from debug containers that share
its namespaces. Then relaunch it with a hardened runtime profile and make it ready again.

## Further reading

- *The Ultimate Docker Container Book*, 4th ed. (Gabriel N. Schenker): ch. 6 "Debugging
  Code Running in Containers" (`exec`, logs, attaching tools), ch. 13 "Securing Containers"
  (least privilege, capabilities, no-new-privileges, read-only roots, seccomp, AppArmor,
  user namespaces) and ch. 10 "Using Single-Host Networking" (sharing a network namespace
  with a toolbox container).
- Docker docs: [Runtime privilege and Linux capabilities](https://docs.docker.com/engine/containers/run/#runtime-privilege-and-linux-capabilities),
  [Seccomp security profiles](https://docs.docker.com/engine/security/seccomp/),
  [AppArmor](https://docs.docker.com/engine/security/apparmor/),
  [Isolate containers with a user namespace](https://docs.docker.com/engine/security/userns-remap/),
  [Rootless mode](https://docs.docker.com/engine/security/rootless/),
  [Protect the Docker daemon socket](https://docs.docker.com/engine/security/protect-access/),
  [docker events](https://docs.docker.com/reference/cli/docker/system/events/).
- Man pages: `capabilities(7)`, `ptrace(2)` (the "Ptrace access mode checking" section),
  `proc_pid_fd(5)`, `prctl(2)` (`PR_SET_NO_NEW_PRIVS`), `seccomp(2)`, `user_namespaces(7)`.
- Kernel docs: [No New Privileges](https://docs.kernel.org/userspace-api/no_new_privs.html),
  [Seccomp BPF](https://docs.kernel.org/userspace-api/seccomp_filter.html).
- Kubernetes: [Debug running pods (ephemeral containers)](https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/),
  [Restrict a container's syscalls with seccomp](https://kubernetes.io/docs/tutorials/security/seccomp/),
  [User namespaces](https://kubernetes.io/docs/concepts/workloads/pods/user-namespaces/).
- [Podman](https://podman.io/) documentation on rootless containers;
  [distroless](https://github.com/GoogleContainerTools/distroless) (`:debug` images).
