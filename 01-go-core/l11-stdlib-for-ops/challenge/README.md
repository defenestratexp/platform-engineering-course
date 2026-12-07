# l11 challenge: `hc`, a health checker that never hangs

**Type:** build to a contract. **Time:** 60-90 minutes.

A cron job checks a list of internal endpoints after every deploy and feeds the results to
the log pipeline. The old shell version hung for an hour when one endpoint accepted the
connection and never answered, and nobody noticed until the next deploy. Write it properly,
in Go, with the standard library.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build -o hc . && ./hc targets.example.txt
```

`work/` is a module, `example.com/healthcheck`, with a stub `main.go` at its root and an
example targets file. Standard library only.

## Contract

### Usage

```
hc [-timeout DURATION] TARGETS
```

- `TARGETS` is a file path, or `-` to read standard input.
- `-timeout` is a `time.ParseDuration` string (default `5s`). It limits **each request as a
  whole**: connecting, waiting for headers, redirects and reading the body.

### Targets

One URL per line. Leading and trailing whitespace is trimmed. Empty lines, and lines whose
first non-space character is `#`, are skipped.

### Checking

- Targets are checked **one after another, in file order**, with an HTTP `GET`. Redirects are
  followed (the reported status is the final one).
- Read the response body, **at most 1 MiB** (1048576 bytes), then close it. Repeated checks
  of the same host must reuse connections (HTTP keep-alive).
- A target is **ok** when a response arrived, its status is 2xx, and reading the body (up to
  the limit) succeeded.

### Output

For each target, exactly one line on **stdout**, written with `log/slog`'s JSON handler:

```json
{"time":"...","level":"INFO","msg":"check","url":"https://example.com/","ok":true,"status":200,"bytes":1256,"latency_ms":84}
{"time":"...","level":"WARN","msg":"check","url":"https://example.com/x","ok":false,"status":0,"bytes":0,"latency_ms":5001,"error":"Get \"https://example.com/x\": context deadline exceeded (Client.Timeout exceeded while awaiting headers)"}
```

| Key | Value |
|---|---|
| `level` | `INFO` when ok, `WARN` otherwise |
| `msg` | `check` |
| `url` | the target exactly as written in the file (after trimming) |
| `ok` | boolean, as defined above |
| `status` | the final HTTP status code, or `0` if no response arrived |
| `bytes` | body bytes read (never more than 1048576) |
| `latency_ms` | integer milliseconds from starting the request to finishing with it |
| `error` | **only** when something failed: the URL couldn't be used, no response arrived, or reading the body failed. A response with a non-2xx status is not an `error`. |

Nothing else goes to stdout. Messages for humans go to stderr.

### Exit codes

`0` every target ok; `1` at least one target not ok; `2` usage problem: wrong arguments, a bad
`-timeout`, an unreadable targets file, or no targets in it.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (takes about 15 seconds)
```

`verify.sh` builds `hc`, starts a local test server with healthy, failing, redirecting, very
large, hanging and half-answering endpoints, runs `hc` against it several ways, and checks
every line, the exit codes, the timings, and how many TCP connections `hc` opened. A run that
doesn't finish in 30 seconds is killed and fails.

## Rules

- No AI assistance. `go doc net/http.Client`, `go doc log/slog`, `go doc bufio.Scanner`,
  `go doc io.LimitReader` and the tutorial are your references.
- Before running `verify.sh`, build your own hanging endpoint and point `hc` at it
  (the tutorial shows how). Write what you saw in `MY-NOTES.md`.
- Don't edit `verify.sh` or `starter/`.
