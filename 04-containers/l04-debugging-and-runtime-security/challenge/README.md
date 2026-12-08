# l04 challenge: the ledger that won't go ready

**Type:** diagnosis + break/fix. **Time:** 60-90 minutes. **Needs:** Docker 24+ on Linux,
`curl` and `sha256sum` for `verify.sh`, and `python3` for `setup.sh`. The services are
distroless images (`gcr.io/distroless/python3-debian12`); your debug containers use
`alpine:3.22`.

## The ticket

> **INC-5521** · Sev 3 · ledger not ready since the last deploy
>
> `ledger` (container `course-m04-l04-ledger`) has reported not ready on `/ready` since
> this morning; `/healthz` is fine. Its log says only `cache check failed:
> ConnectionRefusedError`. The cache (`course-m04-l04-cache`) looks healthy and nobody
> changed it.
>
> Also: memory use on the host creeps up while the ledger runs, though nothing in its
> filesystem seems to grow.
>
> And while you're in there: the quarterly security review flagged `run-ledger.sh` (root,
> an extra capability, the Docker socket, writable filesystem, no limits). Relaunch it to the
> platform's runtime baseline. The images can't be rebuilt today: same image, new launch.

## Setup

```bash
./setup.sh
```

builds both images with settings generated for this run (so your answers are your own),
creates the network `course-m04-l04-net`, starts the cache, and starts the ledger with
`work/run-ledger.sh` as production does. `work/` holds `run-ledger.sh` and `answers.txt`.
Running `./setup.sh` again creates a **new** incident: look everything up again.

Neither image has a shell. `docker exec ... sh` fails; that's the point.

## Part 1: diagnose (work/answers.txt)

Fill in the four answers: the deleted file the ledger is still writing, the cache address
it's configured with, the port the cache really listens on, and the capability the ledger
has beyond Docker's defaults. Find them from **debug containers that share the ledger's and
the cache's namespaces**; the README of this lesson shows how.

## Part 2: relaunch (work/run-ledger.sh)

Change `work/run-ledger.sh` so that it replaces `course-m04-l04-ledger` with a container that:

1. runs the **same image**, `course-m04-l04-ledger:1`, on `course-m04-l04-net`, published on
   `127.0.0.1:18441`;
2. **drops all capabilities** and adds none back (the ledger needs none);
3. sets **no-new-privileges**;
4. has a **read-only root filesystem** (give it what it needs to write, and nothing more);
5. has a **PID limit** (at most 200) and a **memory limit** (at most 256 MiB);
6. runs as a **non-root** user; not privileged, no host namespaces, seccomp and AppArmor left
   on;
7. has **no Docker socket** mounted;
8. **works**: `/healthz` and `/ready` both return 200.

## Done when

`./verify.sh` prints PASS. It checks the answers against hashes setup stored (it tells you
only how many are wrong), runs `work/run-ledger.sh`, inspects the new container's
`HostConfig`, reads the process's UID through a helper container that shares its PID
namespace, and calls `/healthz` and `/ready`. It never reads your script.

## Rules

- No AI assistance. `man 7 capabilities`, `man 5 proc`, `docker run --help`, the Docker
  security docs and this lesson are your references.
- Don't rebuild or change the images, and don't touch `course-m04-l04-cache`.
- Name any debug containers you keep around `course-m04-l04-...` so `teardown.sh` removes
  them (or use `--rm`).
- Debug privileges go on the debug container, never on the ledger.

## Clean up

```bash
./teardown.sh
```

removes every `course-m04-l04-*` container, network and image. `work/` stays.
