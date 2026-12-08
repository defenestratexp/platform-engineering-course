# l10 challenge: HTTPS with timeouts

**Type:** build to a contract. **Time:** about 2 hours. **Needs:** Go 1.25+, curl, openssl,
git, Docker (for the lab database).

The starter in `work/` is notebin at the end of l09: sessions in MySQL, a flash after
saving, all over plain HTTP from `http.ListenAndServe`. Make it a server you configure, on
HTTPS only.

## The task

1. **A certificate.** Generate a self-signed certificate for `localhost` (with
   `subjectAltName` covering `localhost` and `127.0.0.1`) at
   **`work/assets/tls/cert.pem`** and its key at **`work/assets/tls/key.pem`**. Use openssl
   or Go's `generate_cert.go`; the tutorial shows both.
2. **The key never reaches git.** `work/.gitignore` must make git ignore
   `assets/tls/key.pem` (ignoring the whole directory is fine).
3. **An `http.Server` you build**, serving **HTTPS only** on the `-addr` address with that
   certificate:
   - **TLS 1.3 minimum**: a TLS 1.2 client is refused, a TLS 1.3 client works.
   - Plain HTTP to the port gets `400` (net/http does this for you once you serve TLS).
   - Its **`ErrorLog`** goes through your structured logger at **ERROR**, so a failed TLS
     handshake shows up as an ERROR line in your log format.
   - **Timeouts** for reading, writing and idle connections: a client that connects and then
     sends nothing is disconnected **within 10 seconds**.
4. **The session cookie is `Secure`.**

Everything from earlier lessons keeps working over HTTPS (the create form, the flash).

## Setup

```bash
./setup.sh        # copies the starter to work/, recreates the lab database (course-m14-mysql)
cd work
# ... create assets/tls/, .gitignore, the server ...
go run ./cmd/web -dsn "$(../../../lib-notebin/db dsn)"
curl -k https://localhost:4000/
```

`setup.sh` rebuilds the lab database (MySQL in a container on `127.0.0.1:33061`) with the
notes and sessions tables and the `web` account. From `challenge/`, `../../lib-notebin/db dsn`
prints the app's DSN. The vendored modules (MySQL driver, scs) are in `work/vendor`; don't
`go mod tidy`.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh
```

It checks both PEM files exist and the key is git-ignored (by copying `work/` to a temporary
git repository and asking `git check-ignore`), then runs your app and checks: `GET /` over
HTTPS, `400` for plain HTTP, TLS 1.2 refused and 1.3 accepted, a TLS handshake error logged
at ERROR in your format, a `Secure` session cookie after creating a note, and an idle
`openssl s_client` connection cut off within about 10 seconds.

And you can explain every timeout you set, and the value you chose.

## Rules

- **No AI assistance.** The tutorial, `go doc net/http.Server`, `go doc crypto/tls.Config`.
- Don't edit `verify.sh`, `starter/`, or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes the lab database container; work/ (and your certificate) is kept
```
