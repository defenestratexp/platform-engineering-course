# l02 Building images well: BuildKit, caching, secrets, minimal bases, multi-platform

By the end you can write a Dockerfile that rebuilds in a second after a code change, keeps
build secrets out of every layer and out of the history, runs as a non-root user from a
base you chose on purpose, says where it came from in standard labels, and builds for both
amd64 and arm64.

[00 f04](../../00-fundamentals/f04-containers/) covered layers, cache ordering, multi-stage
builds and the cgo trap; [03 l10](../../03-go-devops-tooling/l10-distributing-tools/) covered
images for Go CLIs. This lesson is about the builder itself and the decisions a platform team
reviews: what the cache really keys on, how secrets enter a build, which base to use and what
each choice costs.

## Why it matters on a platform team

Image builds run hundreds of times a day in CI, and the platform team pays for them: in
runner minutes when caching is wrong, in incident response when a token turns up in a public
image's history, and in CVE triage for every package nobody needed in the base. Most
organisations have a "golden" Dockerfile template and a review checklist. You will write the
template, and the checklist is this lesson.

## Concepts

### BuildKit: a graph, not a script

Since Docker 23, `docker build` is BuildKit (through `docker buildx build`). BuildKit turns the
Dockerfile into a dependency graph:

- Each **stage** (`FROM ... AS name`) is a node. Stages that don't depend on each other build
  **in parallel**; a stage nothing in the target needs is **skipped**. `--target name` builds
  up to a named stage, which is how one Dockerfile yields a `test` image and a `runtime` image.
- The parser is a **frontend**. A first line of `# syntax=docker/dockerfile:1` makes BuildKit
  fetch the latest stable Dockerfile frontend (an image) instead of the one built into the
  daemon, so newer instructions work on older engines.
- `--progress=plain` prints every step with its timing and whether it was `CACHED`;
  `docker build --check .` runs the linter without building (it flags, for example, `ARG`s
  whose names look like secrets).

### What the cache keys on

f04 gave the ordering rule. The details that decide whether it works:

- A `RUN` step's key is its **command text** plus the result of the step before it. It does
  not look at the network: `RUN pip install flask` stays cached forever, even after a new
  Flask is released, until something above it changes.
- A `COPY` or `ADD` step's key includes a **checksum of the files' contents and modes**,
  not their timestamps. Touching a file doesn't bust the cache; changing one byte does.
- An `ARG`'s value becomes part of the key for every `RUN` after the point where it is
  declared, in that stage. Declare `ARG VERSION` just before the step that uses it, or a new
  version number re-runs your dependency install.
- CI runners are usually **fresh machines with an empty cache**. Ship the cache with the
  image: `--cache-to type=registry,ref=<repo>:buildcache,mode=max` on one build and
  `--cache-from type=registry,ref=<repo>:buildcache` on the next (GitHub Actions has
  `type=gha`). `mode=max` stores the layers of every stage, not only the final one.

### Cache mounts: caches that are never in the image

`RUN --mount=type=cache,target=<dir>` mounts a directory that **persists between builds** on
that builder but is **never part of any layer**:

```dockerfile
RUN --mount=type=cache,target=/root/.cache/pip pip install -r requirements.txt
RUN --mount=type=cache,target=/root/.cache/go-build --mount=type=cache,target=/go/pkg/mod \
    go build -o /out/app .
```

When the layer *does* have to re-run (you changed `requirements.txt`), pip still finds every
unchanged wheel in its cache and only downloads what's new; Go recompiles only the packages
that changed. The image stays small because the cache isn't in it. For `apt`, add
`sharing=locked`, because apt can't share its cache between concurrent builds. Cache mounts
are local to the builder, so they help developers and long-lived runners; ephemeral CI runners
need the registry cache above as well.

### Secrets in builds

Every way of passing a secret through `ARG` or `ENV` leaks it:

- `ENV TOKEN=...` is stored in the image config; `docker inspect` shows it.
- `ARG TOKEN` is not stored as config, but every `RUN` that runs after it records it in the
  history as `RUN |1 TOKEN=<value> /bin/sh -c ...`, which `docker history --no-trunc` prints.
- `COPY token.txt` followed by `RUN rm token.txt` leaves the file in the `COPY` layer.

A **secret mount** makes the value available to one `RUN` and nothing else:

```dockerfile
RUN --mount=type=secret,id=npm_token \
    NPM_TOKEN="$(cat /run/secrets/npm_token)" npm ci
```

```bash
docker build --secret id=npm_token,src=$HOME/.npm-token .     # from a file
docker build --secret id=npm_token,env=NPM_TOKEN .              # from an environment variable
```

The file exists at `/run/secrets/<id>` (or the `target=` you choose) only while that step
runs, in memory. It is not in a layer, not in the history, and **not in the cache key**, so
rotating the token doesn't invalidate the cache. `env=NAME` on the mount exposes it as an
environment variable instead; `required=true` fails the build if it wasn't passed.
`--mount=type=ssh` does the same for an SSH agent, for `git clone` of private repositories.

Two traps remain. A multi-stage build only keeps the *final* stage's history, so an `ARG`
used in a build stage doesn't reach the shipped image, but it does reach the build cache
and, with `--provenance=mode=max`, the provenance attestation (which records build
arguments). And a secret that the build *writes into a file* is in a layer like anything
else.

### ARG and ENV

| | `ARG` | `ENV` |
|---|---|---|
| Exists | at build time only | at build time and in every container |
| Set by | `--build-arg NAME=value` | the Dockerfile; overridden at run time with `-e` |
| Stored | in the history of each later `RUN` | in the image config |
| Scope | from its declaration to the end of the stage; an `ARG` before the first `FROM` is visible only to `FROM` lines unless redeclared inside the stage | inherited by later stages built `FROM` this one |

The common pattern is to pass build metadata as `ARG` and copy what the app needs at run time
into `ENV`: `ARG VERSION` then `ENV APP_VERSION=$VERSION`. BuildKit also predefines platform
arguments: `BUILDPLATFORM`, `TARGETPLATFORM`, `TARGETOS`, `TARGETARCH` (declare them with
`ARG` to use them).

### The build context and `.dockerignore`

The context (the directory at the end of `docker build`) is sent to the builder before
anything runs, and `COPY . .` copies all of it. A `.dockerignore` file in the context root
excludes paths with glob patterns: `.git`, `**/__pycache__`, `node_modules`, local build
output, and above all `.env` and other local credentials. A line starting with `!` re-includes
something. For several Dockerfiles in one directory, `<name>.Dockerfile.dockerignore` next to
`<name>.Dockerfile` takes precedence. Better still, copy only what the image needs
(`COPY app/ ./app/`) and the ignore file becomes a second line of defence.

### Choosing a base image

| Base | Size | Shell / package manager | libc | Good for | Costs |
|---|---|---|---|---|---|
| `scratch` | 0 | no / no | none | static binaries (Go with `CGO_ENABLED=0`, Rust with musl) | add CA certificates, time zones and `/etc/passwd` yourself |
| distroless (`gcr.io/distroless/static`, `base`, `cc`, `python3`, `java`) | ~2-60 MB | no / no | glibc (except `static`) | most compiled services; some interpreted ones | no shell to debug with (l04); the `:debug` tags add BusyBox; the Python image's version lags upstream Python |
| Wolfi or Chainguard-style | small | optional (`-dev` variants) / `apk` | glibc | low-CVE images rebuilt daily | free tiers usually offer only `latest`; pinning older versions may need a subscription |
| `alpine` | ~8 MB | BusyBox / `apk` | **musl** | small images where you want a shell | musl differs from glibc: DNS resolution (search domains and `ndots` behave differently), slower `malloc` for some workloads, and Python wheels built for glibc (`manylinux`) don't apply, so packages compile from source |
| `debian:*-slim`, `python:*-slim` | 75-180 MB | yes / `apt` | glibc | interpreted languages; anything that needs glibc and tools | more packages, more CVEs to triage |

Size is only one axis. Weigh: the CVE count you will have to triage, how fast the publisher
ships fixes, whether you can debug it, glibc compatibility, and whether you can pin a
version. Whatever you choose, pin it (`python:3.12-slim@sha256:...`) and let a bot propose
updates.

### Non-root, done properly

Set a **numeric** `USER` (Kubernetes' `runAsNonRoot` can only verify numbers). Leave the
application's files **owned by root and not writable** by that user: a compromised process
then can't modify its own code. Give it write access only where it writes, explicitly
(`COPY --chown=10001:10001`, or `RUN mkdir /data && chown 10001 /data`). Running as non-root
in the image is the default; Kubernetes' `runAsUser` and Docker's `--user` can still override
it at run time.

### HEALTHCHECK

`HEALTHCHECK CMD <command>` makes Docker run the command inside the container on a schedule
and mark it `starting`, `healthy` or `unhealthy`. Useful options: `--interval`,
`--timeout`, `--retries`, `--start-period` (failures don't count yet) and
`--start-interval` (check more often during the start period). Two caveats: plain Docker
only **reports** health and doesn't restart anything (Compose `depends_on:
condition: service_healthy` and Swarm act on it), and **Kubernetes ignores HEALTHCHECK**
entirely in favour of its own probes. The command must exist in the image: `curl` isn't in
slim or distroless images, so use the language runtime or a tiny probe binary.

### Labels, annotations, and where an image came from

The OCI image spec defines standard keys under `org.opencontainers.image.`: `source` (the
repository URL), `revision` (the commit), `version`, `created`, `title`, `licenses`,
`vendor`, `base.name`. Set them as `LABEL`s (they land in the image config) from build
arguments:

```dockerfile
ARG VERSION VCS_REF
LABEL org.opencontainers.image.source="https://example.com/platform/geoip-lite" \
      org.opencontainers.image.revision=$VCS_REF \
      org.opencontainers.image.version=$VERSION
```

Registries and scanners read them: an on-call engineer looking at a running container can get
from the image to the exact commit, and GitHub links a package to its repository through
`source`. `docker buildx build --annotation` writes the same keys as manifest or index
**annotations**, which a registry can read without fetching the config blob. Provenance and
SBOM attestations ([11 l03](../../11-devsecops/l03-supply-chain/)) go further.

### Reproducible builds

A **repeatable** build gives the same behaviour from the same inputs; a **reproducible** one
gives the same bytes. Steps towards both: pin the base by digest; pin dependencies exactly
(`pip install --require-hashes`, `go.sum`, a lockfile); avoid `apt-get upgrade` and unpinned
`apt-get install` of versions you didn't choose; set `SOURCE_DATE_EPOCH` (BuildKit uses it for
the image's timestamps, and `--output type=image,rewrite-timestamp=true` also rewrites file
timestamps in new layers). Bit-for-bit reproducibility lets anyone rebuild your image and
check it matches what you shipped.

### Multi-platform images

An image name can point at an **index** with one manifest per platform; `docker pull` picks
the one matching the machine. Build one with:

```bash
docker buildx build --platform linux/amd64,linux/arm64 -t <repo>/app:1.0 --push .
```

There are two ways to produce the non-native half:

- **Emulation.** With QEMU registered through `binfmt_misc`, `RUN` steps for arm64 execute
  under emulation on an amd64 builder. Simple, and often 5-20 times slower.
- **Cross-compilation.** Run the build stage on the builder's own platform with
  `FROM --platform=$BUILDPLATFORM`, and have the compiler target `$TARGETOS/$TARGETARCH`
  (Go: `GOOS=$TARGETOS GOARCH=$TARGETARCH go build`). Only the final stage, which usually
  just copies files, is per-platform. Fast, and no emulation needed.

Without emulation installed, running the wrong architecture fails with
`exec /bin/sh: exec format error`. Storing multi-platform images locally needs the
containerd image store (or `--push` to a registry); the classic store holds one platform
per tag.

## Try it

You need Docker with BuildKit (any current Docker). Work in a scratch directory.

```bash
mkdir -p /tmp/l02 && cd /tmp/l02
printf 'hello\n' > app.txt
echo s3cr3t > tok.txt
cat > Dockerfile <<'EOF'
FROM alpine:3.22
ARG BUILD_TOKEN
RUN --mount=type=secret,id=tok,required=true wc -c /run/secrets/tok
RUN echo "token was ${BUILD_TOKEN:-unset}" > /arg.txt
COPY app.txt /app.txt
EOF

# 1. A secret mount versus a build argument.
docker build -q --secret id=tok,src=tok.txt --build-arg BUILD_TOKEN=leaky -t course-m04-demo:l02 .
docker history --no-trunc --format '{{.CreatedBy}}' course-m04-demo:l02 | grep leaky   # three lines
docker run --rm course-m04-demo:l02 ls /run/secrets       # No such file or directory
docker run --rm course-m04-demo:l02 cat /arg.txt          # token was leaky
docker build --check .                                    # the linter flags ARG BUILD_TOKEN

# 2. What the cache keys on. Same command each time, without --build-arg.
b() { docker build --progress=plain --secret id=tok,src=tok.txt -t course-m04-demo:l02 . 2>&1; }
b | grep -c CACHED     # 1 the first time: BUILD_TOKEN changed (to empty), so both RUNs re-ran
b | grep -c CACHED     # 3: everything cached
touch app.txt
b | grep -c CACHED     # still 3: a new timestamp is not a change
date +%s%N >> app.txt
b | grep 'COPY app.txt' -A1   # DONE, not CACHED: the content changed
```

```bash
# 3. Multi-platform with cross-"compilation": only the final stage is per-platform.
cat > Dockerfile.multi <<'EOF'
FROM --platform=$BUILDPLATFORM alpine:3.22 AS build
ARG BUILDPLATFORM TARGETPLATFORM TARGETARCH
RUN echo "built on $BUILDPLATFORM for $TARGETPLATFORM ($TARGETARCH)" > /built.txt
FROM alpine:3.22
COPY --from=build /built.txt /built.txt
CMD ["cat", "/built.txt"]
EOF
docker buildx build -q --platform linux/amd64,linux/arm64 -f Dockerfile.multi -t course-m04-demo:multi .
docker images --tree course-m04-demo                      # one tag, two platforms
docker run --rm course-m04-demo:multi                     # built on linux/amd64 for linux/amd64
docker run --rm --platform linux/arm64 course-m04-demo:multi
#   exec /bin/cat: exec format error   (unless QEMU binfmt is installed)

docker image rm course-m04-demo:l02 course-m04-demo:multi
cd / && rm -rf /tmp/l02
```

Step 3 needs the containerd image store (the default for new installs of Docker 29 and later;
`docker info -f '{{.DriverStatus}}'` mentions `io.containerd.snapshotter`). On the classic
store, add `--push` to a registry instead of storing the result locally.

## Common mistakes

- **`ARG TOKEN` "because it isn't stored".** It is, in every later `RUN`'s history line.
- **`COPY . .` with no `.dockerignore`.** `.env`, `.git` and local credentials go into the
  build context and into a layer.
- **Dependency installs after `COPY . .`.** Every code change reinstalls everything. The
  symptom is a CI build that never gets faster than about a minute.
- **Cleaning up in a later `RUN`.** The files stay in the earlier layer (f04).
- **`pip install` without `--no-cache-dir` (or a cache mount).** The wheel cache ships in
  the image.
- **`HEALTHCHECK CMD curl ...` on a slim or distroless base.** `curl` isn't there; the
  container goes `unhealthy` with `exec: "curl": executable file not found`.
- **`ARG VERSION` at the top of the Dockerfile.** Every new version invalidates every `RUN`
  below it.
- **Copying a Python virtualenv between stages with different Python versions or paths.**
  The venv's `bin/python` is a symlink to the interpreter it was made with; use the same base
  image in both stages and the same venv path.
- **Alpine for Python services "because it's small".** Wheels for glibc don't apply to musl,
  so packages compile at build time (slow, needs a compiler) or fail.
- **`exec format error`** after building on an arm64 laptop and deploying to amd64 nodes, or
  the reverse. Build for the platform the cluster runs.

## AWS ↔ GCP

| Concept | AWS | GCP |
|---|---|---|
| Managed build service | CodeBuild | Cloud Build |
| Registry with build-cache support | ECR (`--cache-to type=registry,...,image-manifest=true,oci-mediatypes=true`) | Artifact Registry |
| Build secrets from a secret store | CodeBuild `secrets-manager` env vars passed as `--secret id=...,env=...` | Cloud Build `availableSecrets` from Secret Manager, passed the same way |
| Arm nodes (why multi-platform matters) | Graviton instances | Tau T2A and Axion (C4A) machine types |
| Curated bases | ECR Public Gallery, Amazon Linux minimal | distroless, Artifact Registry remote repositories as a pull-through cache |

## Check yourself

1. You change a comment in `main.py` and the dependency install re-runs. Name two different
   causes.
2. Where does a value passed with `--build-arg` end up, and where doesn't it?
3. What does a secret mount give you that a multi-stage build with an `ARG` in the first
   stage doesn't?
4. Your CI runners are ephemeral. Cache mounts don't help them. What does?
5. Give one reason to choose distroless over Alpine for a Python service, and one reason
   Alpine might still be the right call for another service.
6. A colleague's `docker run` on an M-series Mac works and the same image crashes on the
   cluster with `exec format error`. What happened, and what's the build-side fix?

<details>
<summary>Answers</summary>

1. The source is copied before the install (`COPY . .` above `pip install`), or a
   build argument whose value changes (a version, a commit) is declared above the install
   step. (Also possible: the install step reads a file that changes with the code.)
2. In the history entry of every `RUN` after its declaration in that stage (visible with
   `docker history --no-trunc`), in the build cache, and in max-mode provenance. Not in the
   image config, unless you copy it into an `ENV` or `LABEL`.
3. The secret never appears in any history, cache key, cache entry or provenance record, and
   changing it doesn't invalidate the cache. A build-stage `ARG` stays out of the final
   image's history but is still recorded in the cache and in provenance.
4. Exporting and importing the build cache through a registry (or the CI system's cache):
   `--cache-to type=registry,...,mode=max` and `--cache-from`.
5. Distroless: glibc (manylinux wheels install as-is) and no shell or package manager for an
   attacker. Alpine: a shell and `apk` when the service needs tools at run time, or a static
   binary where libc doesn't matter and a small debuggable image is the goal.
6. The image was built for `linux/arm64` only (the Mac's platform) and the nodes are
   `linux/amd64`. Build with `--platform linux/amd64,linux/arm64` (cross-compiling via
   `$BUILDPLATFORM`/`$TARGETARCH`), or at least for the cluster's platform.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a geo-lookup service whose image is over a
gigabyte, runs as root, has the vendor's download token in its history, ships a developer's
`.env`, and takes over fifteen seconds to rebuild after a one-line change. Get it under the size
budget with a non-root user, a health check and proper labels, keep every secret out of it,
and make code-only rebuilds fast while dependency changes still rebuild what they should.

## Further reading

- *The Ultimate Docker Container Book*, 4th ed. (Gabriel N. Schenker): ch. 4 "Creating and
  Managing Container Images" (Dockerfile instructions, cache, multi-stage, `.dockerignore`),
  ch. 5 "Data Volumes and Configuration" (`ARG` versus `ENV`), ch. 13 "Securing Containers"
  (build secrets, non-root users, minimal bases) and ch. 20 "Real-World Containerization
  Patterns" (images in CI/CD).
- Docker docs: [BuildKit](https://docs.docker.com/build/buildkit/),
  [Build cache](https://docs.docker.com/build/cache/) and
  [cache backends](https://docs.docker.com/build/cache/backends/),
  [Optimize cache usage (cache mounts)](https://docs.docker.com/build/cache/optimize/),
  [Build secrets](https://docs.docker.com/build/building/secrets/),
  [Multi-platform builds](https://docs.docker.com/build/building/multi-platform/),
  [Build variables (ARG, ENV, predefined)](https://docs.docker.com/build/building/variables/),
  [Build checks](https://docs.docker.com/build/checks/),
  [Reproducible builds with SOURCE_DATE_EPOCH](https://docs.docker.com/build/ci/github-actions/reproducible-builds/),
  [Dockerfile reference: HEALTHCHECK, RUN --mount](https://docs.docker.com/reference/dockerfile/).
- OCI: [Pre-defined annotation keys](https://github.com/opencontainers/image-spec/blob/main/annotations.md).
- [distroless](https://github.com/GoogleContainerTools/distroless),
  [Wolfi](https://github.com/wolfi-dev/os),
  [Alpine and musl: functional differences from glibc](https://wiki.musl-libc.org/functional-differences-from-glibc.html).
