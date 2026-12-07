# f04 Containers: images, layers, namespaces, cgroups, and what "running" means

By the end you can explain what an image and a container actually are, which kernel features
make a process "a container", why one Dockerfile builds in 2 seconds and another in 2 minutes,
why a container ignores `docker stop`, and how to ship a small, non-root image for a Go
service.

## Why it matters on a platform team

Every workload on a Kubernetes platform is a container image, and most "the pod is broken"
tickets come down to container basics: an image that runs as root and fails admission, a
`CrashLoopBackOff` from a binary that can't find its libraries, a 30-second rollout because
PID 1 ignores `SIGTERM`, an `OOMKilled` from a memory limit, a deploy that pulled a different
`latest` than the one tested. Kubernetes adds scheduling on top. It doesn't change any of this.

## Concepts

### Images and containers

An **image** is two things:

1. An ordered list of **layers**. Each layer is a tar archive of filesystem changes: files
   added, changed, or deleted (a deletion is recorded as a special "whiteout" file).
2. A **config**: JSON that says how to run it: `Entrypoint`, `Cmd`, `Env`, `User`,
   `WorkingDir`, `ExposedPorts`, labels, and the list of layer digests.

Everything is **content-addressed**: a layer's name is the SHA-256 digest of its content, and
the image's **manifest** lists them, so `myapp@sha256:4f2c...` always means exactly the same
bytes. A **tag** such as `myapp:1.4.2` is a human-friendly name that points at a manifest, and
anyone with push rights can move it.

A **container** is not a thing that exists on disk until it runs. It is:

- a **process** (and its children), started from the image's entrypoint and command;
- a **root filesystem** built by stacking the image's layers read-only and adding one thin
  **writable layer** on top (usually with overlayfs: changing a file from a lower layer first
  copies it up into the writable layer);
- a set of **namespaces** that limit what the process can see;
- a **cgroup** that limits and accounts for what it can use;
- plus configuration: environment, user, mounts, published ports.

"The container is running" means "its main process is alive". When that process (PID 1 inside
the container) exits, the container stops, and its exit status is the container's exit code.
`docker run` asks the Docker daemon to do all this; the daemon delegates to **containerd**,
which uses a low-level **runtime** (usually **runc**) to set up the namespaces and cgroup and
exec your process. Kubernetes nodes use containerd too, without Docker.

### Layers and the build cache

Each Dockerfile instruction that changes the filesystem (`RUN`, `COPY`, `ADD`) produces a
layer. Instructions like `ENV`, `USER`, `EXPOSE` and `CMD` only change the config.

When you build, BuildKit (Docker's builder) tries to reuse a cached result for each step. A
step's cache key is the previous step's result plus the instruction itself, and for `COPY`
and `ADD` a checksum of the files being copied. As soon as one step misses the cache, **every
step after it is rebuilt**. So order the Dockerfile from what changes least to what changes
most:

```dockerfile
COPY go.mod go.sum ./
RUN go mod download          # cached until the dependencies change
COPY . .                     # source changes only invalidate from here down
RUN go build -o /out/app .
```

Copy all the source first and every one-line code change re-downloads every dependency.

Two more rules that follow from layers:

- **Deleting a file in a later layer doesn't make the image smaller.** The bytes are still in
  the earlier layer; the later one only hides them. Clean up in the same `RUN` that made the
  mess (`apt-get update && apt-get install -y ... && rm -rf /var/lib/apt/lists/*`), or
  better, use a multi-stage build.
- **The build context** is the directory you pass to `docker build` (the final `.`). It is
  sent to the builder, and `COPY` can only see files inside it. A `.dockerignore` keeps
  `.git`, local build output and secrets out of it.

### Namespaces: what a container can see

A **namespace** gives a process its own private copy of one kind of global resource. A
container is a process placed in a fresh set of them:

| Namespace | Isolates | Effect inside the container |
|---|---|---|
| `pid` | process IDs | the main process is PID 1 and sees only its own descendants |
| `net` | network interfaces, routes, ports, firewall rules | its own `eth0` and `lo`; port 8080 inside doesn't clash with 8080 on the host |
| `mnt` | the mount table | its own root filesystem |
| `uts` | hostname | its own hostname (by default the container ID) |
| `ipc` | System V IPC, POSIX message queues | no shared memory with host processes |
| `user` | user and group ID mappings | UID 0 inside can map to an unprivileged UID outside (rootless containers) |
| `cgroup` | the view of the cgroup tree | sees its own cgroup as the root |

Namespaces are a kernel feature, not a Docker one. You can make one yourself:

```bash
sudo unshare --pid --fork --mount-proc ps -ef     # a new PID namespace: ps is PID 1
ls -l /proc/$$/ns                                  # the namespaces this shell is in
```

Isolation is not virtualisation: every container shares the **host's kernel**. A container
running as root, with extra capabilities, is much closer to root on the host than people
assume, which is why platform teams enforce non-root images.

### cgroups: what a container can use

A **control group** (cgroup) is a set of processes the kernel accounts for and limits as one
unit. With cgroup v2 (the default on current distributions) each container gets a directory
under `/sys/fs/cgroup/`, with files such as:

- `memory.max`: the memory limit. Exceeding it makes the kernel's OOM killer `SIGKILL` a
  process in the group. The container exits with **137** and `docker inspect` shows
  `OOMKilled: true`; Kubernetes reports `OOMKilled`.
- `cpu.max`: a CPU quota per period (for example `50000 100000` = half a CPU). Exceeding it
  **throttles** the process; it is never killed for CPU use. Throttling shows up as latency,
  not errors.
- `pids.max`: a cap on the number of processes, which stops fork bombs.

`docker run --memory 256m --cpus 0.5` writes these files. Kubernetes resource limits become
the same settings on the node. `docker stats` shows live usage against the limits.

### PID 1 and signals

PID 1 in a PID namespace is special in two ways:

1. **No default signal actions.** The kernel only delivers a signal to a namespace's PID 1
   if that process has installed a handler for it (`SIGKILL` and `SIGSTOP` sent from the host
   are the exception). A program that relies on the *default* "terminate on `SIGTERM`"
   behaviour simply ignores `SIGTERM` when it runs as PID 1.
2. **It inherits orphans.** Processes whose parent dies are reparented to PID 1, which must
   `wait` for them, or they stay as zombies.

`docker stop` (and Kubernetes, when it deletes a pod) sends the image's `STOPSIGNAL`
(default `SIGTERM`) to PID 1, waits a grace period (10 seconds for Docker, 30 for
Kubernetes), then sends `SIGKILL`. A container that takes exactly the grace period to stop and
exits with 137 didn't handle `SIGTERM`.

**Which process is PID 1 depends on how you write the command:**

```dockerfile
ENTRYPOINT ["/app/server", "--port", "8080"]    # exec form: the server is PID 1
ENTRYPOINT /app/server --port 8080              # shell form: runs /bin/sh -c "/app/server --port 8080"
```

With the shell form, `/bin/sh` starts first. Many shells (bash, dash, BusyBox `ash`) exec the
last command of a `-c` string directly, so a single simple command often ends up as PID 1
anyway. But add a pipe (`server | tee log`), a second command after it, or a wrapper script
that runs the server without `exec`, and the shell stays PID 1. It has no `SIGTERM` handler,
so it ignores the signal, and the server never hears about it. Use the exec form. In wrapper
scripts, finish with `exec "$@"` so the real program replaces the shell.

If your program spawns children and doesn't reap them, run a tiny init as PID 1:
`docker run --init` (tini), or `tini` in the image. Kubernetes has no `--init`; build it into
the image if you need it.

### Ports and networks

Each container has its own network namespace, connected to a Linux bridge on the host through
a virtual Ethernet pair. So:

- The process must listen on **`0.0.0.0`** (all interfaces) inside the container. Bound to
  `127.0.0.1`, it is reachable only from inside the container itself.
- `EXPOSE 8080` in a Dockerfile is **documentation** in the image config. It opens nothing.
- `docker run -p 127.0.0.1:18080:8080` **publishes** a port: Docker adds NAT rules (and a
  small proxy process for some cases) so that connections to the host's port reach the
  container's. `-p 18080:8080` without an address publishes on every host interface.
- Containers on the same **user-defined network** (`docker network create`, or the one
  `docker compose` creates per project) can reach each other **by name**, through Docker's
  embedded DNS at `127.0.0.11`. The legacy default `bridge` network has no name resolution.

### Volumes and the writable layer

The writable layer belongs to one container and is deleted with it. Anything that must
survive goes somewhere else:

- a **named volume** (`-v pgdata:/var/lib/postgresql/data`), managed by Docker;
- a **bind mount** (`-v "$PWD/conf:/etc/app:ro"`), a host directory mapped in;
- a **tmpfs** mount, in memory, for scratch space.

Mounts bring host file ownership with them. A non-root container (UID 10001, say) can't write
to a bind-mounted directory owned by a host user with UID 1000 unless the permissions allow it.
That is the same UID arithmetic as f01, now across a namespace boundary. Running with
`--read-only` (a read-only root filesystem) plus explicit writable mounts is a good default
and a common platform policy.

### Multi-stage builds

A Go service needs the Go toolchain (about 800 MB) to **build** and nothing but its binary
to **run**. A multi-stage build uses one stage to build and copies only the result into a
second, minimal stage:

```dockerfile
FROM golang:1.25 AS build
WORKDIR /src
COPY go.mod ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -o /out/hello .

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/hello /hello
USER 65532:65532
ENTRYPOINT ["/hello"]
```

Only the last stage ends up in the image. Choices for the runtime stage:

| Base | Size | Has a shell? | Notes |
|---|---|---|---|
| `scratch` | 0 | no | empty: add CA certificates and time zone data yourself if you need them |
| `gcr.io/distroless/static-debian12` | ~2 MB | no | CA certs, tzdata, `/etc/passwd` with a `nonroot` user (UID 65532) |
| `alpine` | ~8 MB | yes (BusyBox) | musl libc, `apk` for packages, handy for debugging |
| `debian:bookworm-slim` | ~75 MB | yes | glibc; for programs that need it |

**`CGO_ENABLED=0` matters.** In the official `golang` images, cgo is enabled by default, and
the `net` and `os/user` packages then link against the C library dynamically. Copy that
binary into `scratch`, distroless `static` or Alpine (which uses musl, not glibc) and the
container fails at start with the most misleading error in containers:

```
exec /app/server: no such file or directory
```

The file is there; the **dynamic loader** it asks for (`/lib64/ld-linux-x86-64.so.2`) isn't.
`file /out/server` in the build stage shows "dynamically linked"; with `CGO_ENABLED=0` it
says "statically linked".

**Non-root.** `USER` sets the UID the process runs as. Use a numeric UID (Kubernetes'
`runAsNonRoot` check can only verify a numeric user, because it can't look names up in the
image's `/etc/passwd`). The process then can't bind ports below 1024 (unless granted a
capability), so listen on 8080, not 80.

### Why `latest` bites

`latest` is not "the newest version". It is just the tag Docker uses when you don't give
one, and it points wherever the last person who pushed it pointed it. Problems that follow:

- **Builds aren't reproducible.** `FROM node:latest` built today and next month gives
  different images from the same Dockerfile.
- **Different machines run different code.** Each node pulls `latest` at a different time,
  or uses a cached copy. Kubernetes defaults `imagePullPolicy` to `Always` for `:latest`
  (and to `IfNotPresent` for other tags), so pods of one Deployment can end up on different
  images.
- **No rollback.** "Deploy the previous version" has no meaning if every version had the same
  name.

Pin a version tag in `FROM` lines and deployments, and for anything security-sensitive pin
the **digest**: `golang:1.25@sha256:...` can never change underneath you. Tools like
Renovate or Dependabot then update the pins deliberately, through review.

## Try it

You need Docker. Use a scratch directory, for example `/tmp/ctr`.

1. **Image anatomy.** `docker pull alpine:3.22`, then `docker image inspect alpine:3.22`
   (find `Config.Cmd`, `RootFS.Layers`) and `docker image history alpine:3.22`.
2. **The writable layer.** `docker run --name w alpine:3.22 sh -c 'echo hi > /x'`, then
   `docker diff w` (shows `A /x`). `docker rm w`.
3. **Namespaces.** `docker run --rm alpine:3.22 ps` shows a tiny process list with `ps` as
   PID 1. `docker run --rm --pid host alpine:3.22 ps | head` shows the host's processes.
4. **cgroup limits.** `docker run --rm --memory 32m alpine:3.22 sh -c 'cat /sys/fs/cgroup/memory.max'`
   prints `33554432`. Then try to use more:
   `docker run --name oom --memory 32m alpine:3.22 sh -c 'tail /dev/zero'` and
   `docker inspect -f '{{.State.ExitCode}} {{.State.OOMKilled}}' oom` (expect `137 true`).
   `docker rm oom`.
5. **PID 1 and signals.** Time `docker stop` on each:

   ```bash
   docker run -d --name s1 alpine:3.22 sleep 300
   time docker stop s1     # ~10 s: sleep as PID 1 has no SIGTERM handler
   docker run -d --name s2 --init alpine:3.22 sleep 300
   time docker stop s2     # fast: tini is PID 1, forwards SIGTERM, and sleep (not PID 1) dies
   docker rm s1 s2
   ```

6. **Cache order.** Write a tiny Go program and the multi-stage Dockerfile above. Build twice
   (the second is all `CACHED`). Change a line of `main.go` and build again: which steps
   rerun? Move `COPY . .` above `go mod download` and repeat.
7. **The cgo trap.** In the same Dockerfile, drop `CGO_ENABLED=0` (and make the program
   import `net`, for example by calling `net.LookupHost`), build, run, and read the error.

## Common mistakes

- **Shell-form `CMD` with a pipe or wrapper script.** The shell is PID 1 and swallows
  `SIGTERM`; every stop takes the full grace period and ends in exit 137.
- **`exec ...: no such file or directory` for a binary that exists.** A dynamically linked
  binary in an image without its loader. Build static (`CGO_ENABLED=0`) or use a matching
  base.
- **Listening on `127.0.0.1` inside the container.** The published port resets or refuses
  connections.
- **Thinking `EXPOSE` publishes a port.** It doesn't; `-p` (or a Kubernetes Service) does.
- **Copying the whole source before installing dependencies.** Every code change re-downloads
  them.
- **`rm` in a later `RUN` to save space.** The bytes stay in the earlier layer.
- **`FROM something:latest`** in production images, and `:latest` in deployments.
- **Running as root** because "it's just a container". Admission policies will reject it, and
  the kernel is shared.
- **Writing state to the container filesystem.** It disappears with the container. Use a
  volume.

## AWS ↔ GCP

| Concept | AWS | GCP |
|---|---|---|
| Image registry | Elastic Container Registry (ECR) | Artifact Registry (Container Registry is retired) |
| Registry authentication | `aws ecr get-login-password \| docker login ...` (12-hour token) | `gcloud auth configure-docker <region>-docker.pkg.dev` (credential helper) |
| Image scanning | ECR basic / enhanced scanning (Amazon Inspector) | Artifact Analysis |
| Run a container without a cluster | ECS on Fargate, App Runner | Cloud Run |
| Managed Kubernetes node runtime | EKS nodes: containerd | GKE nodes: containerd |

## Check yourself

1. What is the difference between an image and a container? What does "the container is
   running" mean?
2. A container takes exactly 10 seconds to stop and exits with 137. What is happening, and
   what are two fixes?
3. Your image is 1.2 GB for a 10 MB Go binary. What is in it, and how do you fix that?
4. A container exits immediately with `exec /app/server: no such file or directory`, but
   `docker run --entrypoint ls ... /app` would show the file. Explain.
5. Which namespace makes it possible for two containers to both listen on port 8080, and what
   makes one of them reachable from the host?
6. A pod's memory limit is 256 MiB and its CPU limit 0.5 CPU. What happens when it tries to
   use 300 MiB? When it tries to use 2 CPUs?

<details>
<summary>Answers</summary>

1. An image is read-only layers plus a config. A container is a process started from that
   image with a writable layer, namespaces and a cgroup. "Running" means its PID 1 is alive.
2. PID 1 didn't act on `SIGTERM`, so Docker sent `SIGKILL` after the grace period (128 + 9).
   Usually PID 1 is a shell (shell-form command, pipe, or wrapper without `exec`), or a
   program with no `SIGTERM` handler. Fixes: exec-form `ENTRYPOINT`, `exec "$@"` in wrappers,
   handle `SIGTERM` in the program, or run an init such as tini.
3. The whole build environment: the Go toolchain, module and build caches, a full OS. Use a
   multi-stage build and copy only the binary into `scratch` or distroless.
4. The binary is dynamically linked and the image lacks the dynamic loader it names (or it
   was built against glibc and the image has musl). The "file not found" refers to the
   loader. Build with `CGO_ENABLED=0`.
5. The network namespace: each container has its own interfaces and port space. Publishing
   with `-p hostport:8080` adds the host-side forwarding that makes one reachable.
6. Memory: the kernel OOM-kills it (exit 137, `OOMKilled`). CPU: it is throttled to half a
   CPU and gets slower; it isn't killed.

</details>

## Further reading

- *The Ultimate Docker Container Book* (Gabriel N. Schenker), 3rd ed.: ch. 3 (mastering
  containers), ch. 4 (creating and managing container images), ch. 5 (data volumes and
  configuration), and the single-host networking chapter.
- Docker docs: [Dockerfile reference](https://docs.docker.com/reference/dockerfile/)
  (exec vs shell form, `STOPSIGNAL`, `USER`),
  [Multi-stage builds](https://docs.docker.com/build/building/multi-stage/),
  [Build cache](https://docs.docker.com/build/cache/),
  [Networking overview](https://docs.docker.com/engine/network/).
- Man pages: `namespaces(7)`, `pid_namespaces(7)`, `cgroups(7)`, `unshare(1)`, `nsenter(1)`.
- Kernel docs: [Control Group v2](https://docs.kernel.org/admin-guide/cgroup-v2.html).
- Kubernetes: [Pod termination](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/#pod-termination),
  [Images (pull policy)](https://kubernetes.io/docs/concepts/containers/images/).
- Distroless images: [github.com/GoogleContainerTools/distroless](https://github.com/GoogleContainerTools/distroless).
