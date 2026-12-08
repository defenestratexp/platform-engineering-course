# l03 challenge: the notes app that forgets

**Type:** break/fix. **Time:** 45-75 minutes. **Needs:** Docker 24+ on Linux (bind-mount
ownership behaves differently on Docker Desktop), `python3` and `curl` for `verify.sh`.
Images build from `python:3.12-slim`.

## The ticket

> **OPS-3188** · notes app on the build host
>
> The notes app moved from the old VM to containers last week and it's been a mess:
>
> - the web page says the API is unreachable, though the API container is "right there";
> - when we got the API to stay up, it died again once security turned on the read-only
>   policy (`--read-only` stays: it's a requirement on this host);
> - every time someone re-runs `run.sh`, all the notes are gone;
> - "Export" fails with `Permission denied`, and someone suggested `chmod 777` on the
>   exports directory. Please don't.
>
> Same images, no Compose on this host: just fix `run.sh`.

## Setup

```bash
./setup.sh
```

builds `course-m04-l03-api:1` and `course-m04-l03-web:1` from `images/`, copies `starter/`
to `work/` (`run.sh` and an empty `exports/` directory), and runs `work/run.sh` once so you
can see the failures. Read `images/*/Dockerfile` and the two programs to learn what each
expects; the API's data directory, the web's API address and its export directory are all
set by environment variables in the images.

## The contract

`work/run.sh`, run from anywhere, any number of times:

1. starts **`course-m04-l03-api`** and **`course-m04-l03-web`** from the `:1` images,
   replacing them if they exist, and exits 0;
2. the web answers on **`127.0.0.1:18431`** (container port 8000), and reaches the API: a note
   posted to `POST /notes` comes back from `GET /notes`;
3. `POST /export` writes a file into **`work/exports/`** on the host, and that directory is
   **not world-writable**;
4. both containers run with a **read-only root filesystem**, as a **non-root** process, not
   privileged and not on the host network;
5. the **API publishes no port** on the host;
6. every volume and network the containers use is named **`course-m04-l03-*`** (so
   `teardown.sh` can find them);
7. notes **survive** `run.sh` replacing the containers, and survive `docker rm -f` of both
   followed by `run.sh`.

## Done when

`./verify.sh` prints PASS. It runs `work/run.sh` three times (fresh, over running
containers, after removing them), posts and reads a note, exports, and checks each
container's settings with `docker inspect` and the process UID from `/proc/1/status`. It
never reads `run.sh`.

## Rules

- No AI assistance. `docker network --help`, `docker run --help` (look at `--mount`,
  `--tmpfs`, `--user`, `--network-alias`), the Docker storage and networking docs, and
  `docker logs` are your tools.
- Don't change the images or the programs: everything goes in `run.sh`.
- No `chmod 777`, no `--privileged`, no `--user 0`.
- Fix one symptom at a time, in the order you find them, and note the error each one gave.

## Clean up

```bash
./teardown.sh
```

removes every `course-m04-l03-*` container, volume, network and image. `work/` (and its
exports) stays.
