# 04 Containers

Image building, multi-stage and minimal images, registries, scanning, runtime security,
Compose for local stacks. *(Schenker)*

The lessons go underneath the basics from [00 f04](../00-fundamentals/f04-containers/): how a
container is put together on a Linux host and how to look at each piece, how to build images a
platform team will accept, how containers find each other and keep their data with plain
`docker run`, and how to debug and lock down images that have no shell. The Compose drills
below practise the multi-container side through `docker compose`. Image scanning, signing and
Pod Security live in [11 DevSecOps](../11-devsecops/); images for Go CLIs in
[03 l10](../03-go-devops-tooling/l10-distributing-tools/).

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Container internals: the runtime chain, OCI specs, namespaces and cgroups v2 from the host, overlayfs, PID 1, signals, zombies, exit codes](l01-container-internals/) | diagnosis + break/fix: explain three misbehaving containers from `/proc` and `inspect`, then fix two images so they stop in under 2 s and leave no zombies | Docker on Linux, `python3`, `curl` |
| l02 | [Building images well: BuildKit, the cache, cache and secret mounts, ARG vs ENV, `.dockerignore`, base images, non-root, HEALTHCHECK, OCI labels, reproducibility, multi-platform](l02-building-images-well/) | break/fix to a contract: a 1.7 GB, root, leaky image under 225 MB, non-root, healthy, labelled, no secret in any layer or the history, with sub-8 s code-only rebuilds | Docker with BuildKit, internet, `python3`, `curl` |
| l03 | [Networking and storage: bridges, embedded DNS, published ports and NAT, volumes vs bind mounts vs tmpfs, UIDs across mounts, read-only roots](l03-networking-and-storage/) | break/fix: rewrite a two-container `run.sh` so the front end finds the API by name, data survives recreation, exports work without `777`, all read-only and non-root | Docker on Linux, `python3`, `curl` |
| l04 | [Debugging and runtime security: tools-free images, debug containers and `/proc`, capabilities, no-new-privileges, seccomp, limits, user namespaces and rootless, the Docker socket](l04-debugging-and-runtime-security/) | diagnosis + break/fix: investigate a distroless service from namespace-sharing debug containers, then relaunch it hardened and ready | Docker on Linux, `curl`, `python3` |

Order: l01 first; l02 and l03 in either order; l04 last (it uses l01's `/proc` and l03's
read-only mounts). Each challenge names everything it creates `course-m04-lNN-*`, and its
`teardown.sh` removes exactly those.

## Prerequisites

- [00 f04 Containers](../00-fundamentals/f04-containers/) (images, layers, the namespace
  table, multi-stage builds) and [00 f01](../00-fundamentals/f01-shell-linux/) (processes,
  permissions, UIDs).
- A Linux Docker host for l01, l03 and l04: they read the host's `/proc` and
  `/sys/fs/cgroup`, which Docker Desktop hides inside a VM.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [a1](drills/a1-compose-service-dns/) `a1-compose-service-dns` | Compose: connection refused between services | ~20m | Docker + Compose |
| [a2](drills/a2-compose-bind-address/) `a2-compose-bind-address` | Compose: published port refuses connections *(planned: spec only)* | ~25m | see Setup |
| [a3](drills/a3-compose-env-precedence/) `a3-compose-env-precedence` | Compose: wrong password despite the env file *(planned: spec only)* | ~25m | see Setup |
| [a4](drills/a4-compose-startup-order/) `a4-compose-startup-order` | Compose: api crashes on first start, fine on retry *(planned: spec only)* | ~25m | see Setup |
| [a5](drills/a5-compose-volume-shadowing/) `a5-compose-volume-shadowing` | Compose: MODULE_NOT_FOUND after adding a bind mount *(planned: spec only)* | ~20m | see Setup |
| [a6](drills/a6-compose-exits-zero/) `a6-compose-exits-zero` | Compose: worker exits immediately with code 0 *(planned: spec only)* | ~20m | see Setup |
