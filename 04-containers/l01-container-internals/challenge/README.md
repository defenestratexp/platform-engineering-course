# l01 challenge: three containers, three symptoms

**Type:** diagnosis + break/fix. **Time:** 45-75 minutes. **Needs:** Docker 24+ on a Linux
host (not Docker Desktop: you will read the host's `/proc`), `python3` and `curl` for
`verify.sh`, and `sudo` if you want `nsenter`. The images build from `python:3.12-slim`.

## The tickets

> **OPS-3101** · gateway · Every deploy of the gateway takes ten seconds longer than it
> should, per instance, and the logs always end without the "stopped cleanly" line the
> service prints on SIGTERM. The developers say the shutdown handler is there and tested.
<!-- next ticket -->
> **OPS-3107** · batch · The nightly reconciliation dies within seconds of starting. Its
> log just stops. Nobody changed the code.
<!-- next ticket -->
> **OPS-3112** · spooler · The node's process count climbs all day while the spooler runs,
> and it takes ten seconds to stop.

## Setup

```bash
./setup.sh
```

It builds the three services from `starter/` as they shipped and starts them as
`course-m04-l01-gateway` (published on `127.0.0.1:18411`), `course-m04-l01-batch` (under a
memory limit) and `course-m04-l01-spooler`. It copies `starter/` to `work/`: the services'
sources and Dockerfiles, and `answers.txt`.

**Leave the three `course-m04-l01-*` containers alone** until `verify.sh` passes: the
answers are checked against them as they are. If you do break them, `./setup.sh` again
recreates them (your `work/` is kept), and any answers that depend on the running
containers have to be looked up again.

## Part 1: diagnose (work/answers.txt)

Fill in every `KEY=VALUE` in `work/answers.txt`. Each one is something you can observe from
the host with `docker inspect`, `docker top`, `ps`, `/proc/<pid>/...` and
`/sys/fs/cgroup/...`. None of it needs you to change or restart anything.

## Part 2: fix (work/gateway, work/spooler)

Change what's in `work/gateway/` and `work/spooler/` so that, built with a plain
`docker build` and run with a plain `docker run` (no `--init`, no extra flags):

1. **gateway:** `GET /healthz` returns `200` with `ok <n> routes` (the routing table its
   entrypoint prepares must still be prepared), and `docker stop` returns in **under
   2 seconds** with exit code **0** (its own clean shutdown ran).
2. **spooler:** keeps starting jobs (two a second, `GET /stats`), has **no zombie
   processes** after running for a while, and `docker stop` returns in **under 2 seconds**.

## Done when

```bash
./verify.sh
```

prints PASS. It checks each answer against the live containers, then builds `work/gateway`
and `work/spooler`, runs each, measures `docker stop` (a slow stop is retried once before it
counts), and counts zombies from the host's `/proc`. It never reads your Dockerfiles.

## Rules

- No AI assistance. `man proc`, `man pid_namespaces`, the kernel's cgroup v2 document and
  the tutorial are your references.
- Don't change `gateway.py`'s shutdown logic or the spooler's job loop: the fix is about
  how they're started, not what they do. (Any Dockerfile or entrypoint change is fair game.)
- One change at a time, and write down what you expected before each check.

## Clean up

```bash
./teardown.sh
```

removes every `course-m04-l01-*` container and image. `work/` stays.
