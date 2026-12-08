# l07 challenge: middleware for every response

**Type:** build to a contract. **Time:** about 1.5 hours. **Needs:** Go 1.25+, curl, Docker
(for the lab database).

The starter in `work/` is notebin at the end of l06: real notes rendered through cached
templates. Every response should now pass through a small, deliberate middleware chain.

## The task

1. **Security headers on every response:** pages, static files, and the `404` and `405`
   answers the router writes itself.

   | Header | Value |
   |---|---|
   | `Content-Security-Policy` | contains `default-src 'self'` |
   | `Referrer-Policy` | `strict-origin-when-cross-origin` |
   | `X-Content-Type-Options` | `nosniff` |
   | `X-Frame-Options` | `deny` |
   | `X-XSS-Protection` | `0` |

2. **One request log line per request**, at INFO in your structured log, containing at
   least the method and the request URI (remote address and protocol are welcome). Each
   request is logged **once**.
3. **Panic recovery:** a panic in a handler becomes a `500` for the client, with the
   connection closed (`Connection: close`), and the error logged through your l03
   server-error helper. The process keeps serving.
4. The middleware is composed in **one readable place** (your routes function).

Standard library only (no middleware libraries are vendored).

## Setup

```bash
./setup.sh        # copies the starter to work/, recreates the lab database (course-m14-mysql)
cd work
go run ./cmd/web -dsn "$(../../../lib-notebin/db dsn)"
```

`setup.sh` rebuilds the lab database (a MySQL container on `127.0.0.1:33061`) with the notes
table and the `web` account this lesson starts from. `../../lib-notebin/db dsn` (from
`challenge/`) prints the DSN; `db web` opens a mysql client as the app user. The MySQL driver
is already in `work/vendor`; Go uses it automatically.

## Checking panic recovery by hand

`verify.sh` can't make your handlers panic from outside, so prove it yourself: add a
temporary route whose handler panics, then

```bash
curl -i localhost:4000/<your panic route>   # expect 500 and Connection: close
curl -i localhost:4000/                     # the server still answers
```

Check the log line, then **delete the temporary route**. l14's tests will cover recovery
for good.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh
```

It builds your app, runs it on a spare port against the lab database, checks the headers on
`GET /`, a `404`, a static file and a `405`, and looks for exactly one INFO log line for an
unknown URL. And you have done the panic check above and can draw your middleware order.

## Rules

- **No AI assistance.** Use the tutorial, `go doc net/http`, MDN and OWASP.
- Don't edit `verify.sh`, `starter/`, or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes the lab database container; work/ is kept
```
