# l16 A small, non-root, multi-stage image

By the end you can package a Go web service as a container image that holds one static
binary and nothing else: built in one stage with a pinned toolchain, copied into a runtime
stage with no shell and no package manager, running as a numeric non-root user, with
secrets and certificates mounted at run time rather than baked in.

## Why it matters on a platform team

Every service a platform runs arrives as an image, and the image decides a lot: how long a
pull takes on a cold node, how many CVEs the scanner reports, whether an attacker who gets
code execution finds a shell and `curl` waiting, and whether the pod passes the cluster's
admission policy (`runAsNonRoot`, read-only root filesystem). Platform teams usually own the
base images and the Dockerfile templates other teams copy, so the defaults they pick are
multiplied across hundreds of repositories.

## Concepts

### What an image is

An image is an ordered stack of filesystem **layers** plus a small JSON **config**: the
entrypoint, default arguments, environment, working directory, exposed ports and the user
to run as. Each `RUN`, `COPY` and `ADD` instruction in a Dockerfile produces a layer; the
other instructions only change the config. Layers are cached and shared: if an instruction
and everything it depends on are unchanged since the last build, Docker reuses the old
layer instead of running it again.

Two consequences:

- **Order instructions from least to most frequently changed.** Once one layer changes,
  every layer after it is rebuilt.
- **Deleting a file in a later layer doesn't shrink the image.** The bytes are still in the
  earlier layer. Anything you don't want shipped must never be added in the first place.

### Multi-stage builds

A Go program needs a compiler to build and nothing at all to run, if it's built statically.
A multi-stage Dockerfile expresses exactly that:

```dockerfile
FROM golang:1.25.5 AS build        # stage 1: has the toolchain
WORKDIR /src
COPY . .
RUN CGO_ENABLED=0 go build -o /out/hello ./cmd/hello

FROM scratch                       # stage 2: empty
COPY --from=build /out/hello /hello
ENTRYPOINT ["/hello"]
```

Only the **last** stage becomes the image. The build stage, with its gigabyte of toolchain
and your source code, is thrown away; `COPY --from=build` reaches into it for the one file
you want.

### Static binaries and `CGO_ENABLED=0`

By default, `go build` on Linux may link a few packages (`net` for DNS resolution, `os/user`)
against the system C library through cgo. The result runs fine on the build machine and
fails on `scratch` or distroless-static with a baffling error:

```
exec /hello: no such file or directory
```

The file exists; the dynamic loader it names (`/lib64/ld-linux-x86-64.so.2`) doesn't.
`CGO_ENABLED=0` makes Go use its pure-Go implementations and produce a fully static binary.
Check with `file hello` (it should say "statically linked") or `ldd hello` ("not a dynamic
executable").

Two more flags are worth knowing:

- `-trimpath` removes your local filesystem paths from the binary (they show up in panics
  and leak your directory layout).
- `-ldflags="-s -w"` strips the symbol table and DWARF debug data, typically saving a
  quarter of the size. Stack traces still work; debuggers don't.

### Vendored dependencies and the build cache

The usual pattern copies `go.mod` and `go.sum` first and runs `go mod download` in its own
layer, so dependencies are fetched once and reused until `go.mod` changes. When a module
**vendors** its dependencies (a `vendor/` directory with `modules.txt`), the source of every
dependency is already in the build context. Build with `-mod=vendor` and the build needs no
network at all, which also means no proxy, no private-module credentials and no surprise when
an upstream tag disappears. Copy `vendor/` before the rest of the source so its layer is
reused while you edit your own code.

### Runtime base: scratch or distroless

| Base | Contains | Use when |
|---|---|---|
| `scratch` | nothing | static binary, and you add CA certificates and `/etc/passwd` yourself if needed |
| `gcr.io/distroless/static-debian12` | CA certificates, time zone data, `/etc/passwd` with a `nonroot` user (UID 65532), no shell | static binary; the common default |
| `gcr.io/distroless/base-debian12` | the above plus glibc | a binary that must link against libc |
| `alpine`, `debian-slim` | a shell and package manager | you genuinely need tools at run time |

No shell means `docker exec -it ... sh` fails. That's the point: there is nothing for an
intruder to use either. When you need to look inside a running container, Kubernetes has
ephemeral debug containers (`kubectl debug`), which attach a tools image to the pod's
namespaces only when someone asks.

### Users: why numeric matters

`USER nonroot` sets the user by **name**. The container runtime resolves the name through the
image's `/etc/passwd` when the container starts. Kubernetes' `runAsNonRoot: true` check,
however, runs in the kubelet **before** the container starts, and it only trusts a numeric
UID: with a name it can't prove the user isn't root, and refuses to start the pod with

```
Error: container has runAsNonRoot and image has non-numeric user (nonroot), cannot verify user is non-root
```

Write `USER 65532:65532` (UID:GID). Then think about files the process must read. A private
key created on your machine is typically mode `0600`, owned by you. Mount it into a container
running as UID 65532 and the app gets `open /tls/key.pem: permission denied`. Fix it where the
key is provided (ownership or group-readable permissions on the mount), never by running as
root.

### `ENTRYPOINT` and `CMD`

`ENTRYPOINT ["/app"]` makes the image behave like the program: everything after the image
name on `docker run` becomes the program's arguments.

```bash
docker run --rm myimage -addr=:8080 -verbose
```

`CMD` supplies default arguments that are replaced by anything you pass. Use the JSON (exec)
form. The shell form, `ENTRYPOINT /app`, runs `/bin/sh -c /app`: it needs a shell the image
doesn't have, and the shell, not your app, becomes PID 1 and receives `SIGTERM` (l19).

### The build context and `.dockerignore`

`docker build DIR` sends everything under `DIR` to the builder before any instruction runs.
`COPY . .` then copies all of it. Without a `.dockerignore`, that includes `.git` (your full
history), local certificates and keys, editor junk and old binaries. The syntax is like
`.gitignore`:

```
.git
*.pem
/bin
```

A file excluded by `.dockerignore` can't be copied even by accident, which is stronger than
remembering not to.

### Configuration at run time

An image should be the same bytes in every environment. Anything that differs (addresses,
database credentials, certificates) comes in at run time: flags, environment variables,
mounted files. Give file locations as flags with sensible defaults so the same binary runs on
a laptop (`./certs/server.pem`) and in a container (`/tls/tls.crt`).

## Try it

A throwaway program, in an empty directory:

```bash
mkdir /tmp/imgdemo && cd /tmp/imgdemo
go mod init example.com/imgdemo
mkdir -p cmd/hello
cat > cmd/hello/main.go <<'GO'
package main

import (
	"fmt"
	"os"
)

func main() { fmt.Println("uid", os.Getuid(), "args", os.Args[1:]) }
GO
```

Build it the naive way and look at the size:

```bash
cat > Dockerfile <<'DF'
FROM golang:1.25.5
WORKDIR /src
COPY . .
RUN go build -o /hello ./cmd/hello
ENTRYPOINT ["/hello"]
DF
docker build -q -t imgdemo:fat . && docker image ls imgdemo
docker run --rm imgdemo:fat a b          # uid 0: root
```

Now rewrite it as two stages, ending `FROM gcr.io/distroless/static-debian12` with
`USER 65532:65532`, and compare:

```bash
docker build -q -t imgdemo:slim . && docker image ls imgdemo
docker run --rm imgdemo:slim a b         # uid 65532
docker run --rm --entrypoint sh imgdemo:slim   # fails: no shell
docker history imgdemo:slim              # what each layer added
```

Finally, remove `CGO_ENABLED=0` (if you set it), import `os/user` and call `user.Current()`,
rebuild on `scratch`, and read the error. Clean up with `docker rmi imgdemo:fat imgdemo:slim`.

## Common mistakes

- **`exec /app: no such file or directory`** on scratch or distroless-static: a dynamically
  linked binary. Build with `CGO_ENABLED=0`.
- **`exec format error`**: the binary was built for another CPU architecture (an arm64
  laptop, an amd64 cluster). Set `GOOS`/`GOARCH`, or use `docker buildx --platform`.
- **`open /tls/key.pem: permission denied`** after switching to non-root: the key is `0600`
  and owned by someone else. Fix the mount's permissions, not the user.
- **`container has runAsNonRoot and image has non-numeric user`**: use a numeric `USER`.
- **A 300 MB image**: the final stage is still the toolchain image, or the build stage was
  never split off.
- **Every edit rebuilds everything**: `COPY . .` comes before the dependency layer.
- **`inconsistent vendoring`** during the build: `go.mod` and `vendor/modules.txt`
  disagree. Run `go mod vendor` (with network) and commit both.
- **Secrets in layers**: an `ARG` or `ENV` holding a password, or a key file `COPY`ed and
  later deleted. Both stay readable with `docker history` or by unpacking the layer.

## AWS ↔ GCP

The image is the same everywhere; only the registry differs. Amazon ECR and Google Artifact
Registry both scan images on push (ECR basic scanning or Amazon Inspector; Artifact Analysis
on GCP), both support immutable tags, and both authenticate nodes through the cloud's own
identity (the EKS node role, the GKE node service account) rather than pull secrets. A
distroless image produces far fewer findings in either scanner because there is almost
nothing in it to be vulnerable.

## Check yourself

1. Why doesn't `RUN rm -rf /src` at the end of a single-stage Dockerfile make the image
   smaller?
2. Your binary runs on your laptop but the container exits with `no such file or directory`
   for a file that is plainly there. What's the likely cause and the fix?
3. Why does Kubernetes care whether `USER` is a name or a number?
4. You put `COPY . .` as the first instruction after `FROM`. What does that cost you on every
   build?
5. What would `ENTRYPOINT /web` (no brackets) change about signals and about the base image
   you can use?
6. Name two things `.dockerignore` protects you from.

<details>
<summary>Answers</summary>

1. Layers are additive. The files are still in the earlier layer; the `rm` only adds a layer
   that hides them.
2. A dynamically linked binary looking for a dynamic loader that the image doesn't have.
   Build with `CGO_ENABLED=0`, or use a base with libc.
3. The kubelet checks `runAsNonRoot` before the container starts, without reading the
   image's `/etc/passwd`, so only a numeric non-zero UID can be verified.
4. Any change to any file invalidates that layer and every layer after it, so every build
   recompiles from nothing instead of reusing cached dependency layers.
5. It runs through `/bin/sh -c`, which needs a shell (so no distroless or scratch), and the
   shell becomes PID 1 and receives `SIGTERM`, usually without passing it on to the app.
6. Secrets and keys ending up in the image, and `.git` (history, possibly with old secrets)
   being shipped; also slow builds from huge contexts.

</details>

## Further reading

- *Let's Go* (Alex Edwards): the app being packaged; ch. 12 (embedding) is why one binary is
  enough. Containers are beyond the book.
- Docker docs: [Multi-stage builds](https://docs.docker.com/build/building/multi-stage/),
  [Build context and .dockerignore](https://docs.docker.com/build/concepts/context/),
  [Dockerfile reference: ENTRYPOINT, CMD, USER](https://docs.docker.com/reference/dockerfile/),
  [Build cache](https://docs.docker.com/build/cache/).
- [Distroless images](https://github.com/GoogleContainerTools/distroless) (what each variant
  contains, the `nonroot` tag).
- Go: [`go help buildflag`-style reference for `-trimpath`, `-ldflags`, `-mod`](https://pkg.go.dev/cmd/go#hdr-Compile_packages_and_dependencies),
  [Vendoring](https://go.dev/ref/mod#vendoring).
- Kubernetes: [Configure a Security Context](https://kubernetes.io/docs/tasks/configure-pod-container/security-context/)
  (`runAsNonRoot`, `runAsUser`).
- Module 04 of this course, [Containers](../../04-containers/), for image internals in depth.
