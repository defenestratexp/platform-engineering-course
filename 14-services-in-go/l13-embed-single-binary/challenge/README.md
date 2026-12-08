# l13 challenge: notebin as one binary

**Type:** build to a contract. **Time:** about 1 hour. **Needs:** Go 1.25+, Docker, curl.

notebin reads its templates and stylesheet from `./assets/...` at run time, so it only works
when started from the right directory. Make the binary self-contained.

## The task

- Embed the page templates and the static files in the binary with `//go:embed`.
- The template cache and the static file server read from the embedded filesystem.
- The TLS certificate and key are **not** embedded. They still come from
  `./assets/tls/cert.pem` and `./assets/tls/key.pem` on disk (l16 turns these into flags).

The contract `verify.sh` checks, after copying **only** `work/assets/tls/` into an empty
directory and starting your binary there:

| Request | Expected |
|---|---|
| `GET /` | `200`, an HTML page |
| `GET /static/css/main.css` | `200`, `text/css`, the same bytes as `work/assets/static/css/main.css` |
| `GET /user/login` | `200` |
| `GET /static/no-such-file.css` | `404` |
| the binary itself | contains no PEM private key |

Behaviour from earlier lessons (HTTPS, sessions, accounts) must keep working; the verifier
starts the app with `-dsn` exactly as before.

## Setup

```bash
./setup.sh        # starter to work/, database at stage "users", TLS certificate in work/assets/tls/
cd work
DSN=$(../../../lib-notebin/db dsn)
go build -o /tmp/notebin ./cmd/web
mkdir -p /tmp/elsewhere/assets && cp -R assets/tls /tmp/elsewhere/assets/
(cd /tmp/elsewhere && /tmp/notebin -dsn "$DSN")
```

Run it from somewhere other than `work/` before you trust it.

## Done when

```bash
./verify.sh       # from challenge/
```

## Rules

- **No AI assistance.** `go doc embed`, `go doc io/fs` and the tutorial are your references.
- Don't edit `verify.sh`, `starter/` or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes the lab database container; work/ is kept
```
