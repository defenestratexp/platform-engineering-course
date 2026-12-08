# l16 challenge: one binary in a tiny image

**Type:** build to a contract. **Time:** about 1.5 hours. **Needs:** Docker, Go 1.25+,
openssl.

notebin is one binary now (l13): templates and static files are inside it, and only the TLS
certificate and key live on disk. Package it so it can run anywhere a container runs, with
nothing in the image except that binary.

## The task

The starter in `work/` is the app as l15 left it, with dependencies vendored in
`work/vendor/`.

1. **Make the TLS file locations configurable.** Add flags **`-tls-cert`** and **`-tls-key`**.
   The defaults can stay `./assets/tls/cert.pem` and `./assets/tls/key.pem`, so running from
   `work/` still works. Certificates are mounted at run time, never baked into the image.
2. **Write `work/Dockerfile`:**
   - a build stage on a Go toolchain image **pinned to an exact version** (a tag like
     `golang:1.25.5`, never `latest` or a bare `golang`), building a **static** binary. The
     dependencies are vendored, so build with `-mod=vendor`; the build needs no module
     download;
   - a final stage with **no shell, no package manager and no Go toolchain** (distroless
     static or `scratch`), containing no Go source;
   - a **numeric, non-root** `USER`;
   - an `ENTRYPOINT` that is the app, so arguments after the image name are app flags;
   - the app listens on `:4000` by default (it already does).
3. **Write `work/.dockerignore`** so `.git`, TLS keys and certificates, and local build output
   never reach the build context.
4. The final image is **under 40 MB**.

`verify.sh` checks, from the outside:

| Check | How |
|---|---|
| `docker build work/` succeeds | builds `course-m14-notebin:verify-<pid>` |
| size under 40 MB | `docker image inspect` |
| `User` is numeric and not 0 | image config |
| an `ENTRYPOINT` is set | image config |
| no `sh`, `bash`, `dash` or `busybox` in `bin/` or `usr/bin/` | the exported filesystem |
| no Go toolchain, no `.go` files or `go.mod`, no `.git/`, no `*.key` or `key.pem` | the exported filesystem |
| it serves HTTPS | runs it with `--network host`, your certificate and key copied to a temp dir and mounted read-only at `/tls`, and `-addr=:4471 -dsn=... -tls-cert=/tls/cert.pem -tls-key=/tls/key.pem`; then `GET /` and `GET /static/css/main.css` must be `200` |
| the process isn't root | the UID of the running process on the host |

## Setup

```bash
./setup.sh        # copies the starter to work/, starts the lab database (stage 'users'),
                  # writes a self-signed certificate to work/assets/tls/ (git-ignored)
cd work
go build ./cmd/web && ./web -help     # your new flags should be listed
```

The first `docker build` pulls your build and runtime base images; give it a few minutes.
Run your own image the way the grader will:

```bash
docker build -t course-m14-notebin:dev .
docker run --rm --network host -v "$PWD/assets/tls:/tls:ro" course-m14-notebin:dev \
    -dsn="$(../../../lib-notebin/db dsn)" -tls-cert=/tls/cert.pem -tls-key=/tls/key.pem
```

That run will probably fail to read the key, which is `0600` and owned by you. Work out why
before you work out how the grader gets around it. Name any images you build
`course-m14-...` so teardown removes them.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh
```

And you can explain every line of your Dockerfile, including why each instruction is where
it is.

## Rules

- **No AI assistance.** Docker's reference docs and `go help build` are your references.
- The image must not run as root, even "just for now".
- Don't edit `verify.sh`, the starter, or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes the lab database and any course-m14-* images; keeps work/
```
