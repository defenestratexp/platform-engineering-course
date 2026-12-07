# f04 challenge: package `tinyweb` properly

**Type:** build to a contract. **Time:** 30-60 minutes.

`app/` holds `tinyweb`, a small Go HTTP service (read `app/main.go`; you don't need to
change it). Write the Dockerfile that a platform team would accept for it.

Put it at **`challenge/work/Dockerfile`** (create `work/`; it is git-ignored). It is built
with `challenge/` as the build context, the same way `verify.sh` does it:

```bash
cd challenge
docker build -f work/Dockerfile -t f04-tinyweb:dev .
```

so `COPY app/ ...` reaches the source. You don't need Go installed on your machine; build it
inside the image.

## Contract

1. **It builds** with the command above.
2. **Multi-stage:** the final image contains no Go toolchain or module cache.
3. **Small:** the image is at most **30 MB** (as `docker image inspect -f '{{.Size}}'`
   reports it).
4. **Non-root:** the image config sets a non-root user, and the running process's UID
   (`GET /id`) is not 0.
5. **Declares its port:** the image config exposes `8080/tcp`.
6. **Serves:** run with `-p 127.0.0.1:18404:8080`, `GET /healthz` returns `200 ok` within
   15 seconds.
7. **Stops cleanly:** `docker stop -t 10` returns in **under 5 seconds** and the container's
   exit code is **0**.

## Try it yourself before verifying

```bash
docker run -d --name f04-test -p 127.0.0.1:18404:8080 f04-tinyweb:dev
curl -s http://127.0.0.1:18404/healthz
curl -s http://127.0.0.1:18404/id
time docker stop f04-test
docker inspect -f '{{.State.ExitCode}}' f04-test
docker rm f04-test
```

## Done when

```bash
./verify.sh      # exit 0 = PASS (it builds, runs and removes its own container and image)
./teardown.sh    # removes f04-test / f04-verify containers and the f04-tinyweb images
```

## Rules

- No AI assistance. The Dockerfile reference, `docker image inspect`, `docker history` and
  the tutorial are your references.
- Don't modify `app/` or `verify.sh`.
- In `MY-NOTES.md`, explain which process is PID 1 in your image and what happens, step by
  step, between `docker stop` and the exit code 0.
