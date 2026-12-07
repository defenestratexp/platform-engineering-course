# l04 challenge: a fleet health scanner that knows its limits

**Type:** build to a contract. **Time:** 90-120 minutes.

The on-call runbook starts with "check every endpoint in the fleet". The current script curls
them one after another and takes 20 minutes; the last attempt to parallelise it opened 3,000
connections at once and got the monitoring token rate limited for the whole company. Write
the package the new tool will use: scan every endpoint **concurrently but never more than N
at a time**, give each endpoint its own timeout, respect an overall deadline, and support
both "tell me about everything" and "stop at the first broken one".

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...     # fails: Scan isn't written yet
go doc -all .
```

`work/` is a module, `example.com/scan`: `scan.go` (the types, `ErrUnhealthy`, and a stub
`Scan`), `scan_test.go`, and a `vendor/` directory holding `golang.org/x/sync` (for
`errgroup`), so everything builds offline. Use the standard library plus
`golang.org/x/sync`; nothing else is available. `deps.go` only keeps the vendored module in
the build; delete it once your code imports `errgroup`.

## Contract

The doc comment on `Scan` is the contract. In short:

- One `GET` per endpoint, with the client you're given. Read and close every response body.
- **At most `Concurrency` requests in flight** at any moment, and keep that many busy while
  endpoints remain.
- **Per-host timeout** (`PerHost`): a request that takes longer is abandoned; its `Result`
  has `Status` 0 and an `Err` that `errors.Is(err, context.DeadlineExceeded)`. A refused or
  reset connection gives `Status` 0 and that error. A response of any status gives that
  `Status`, `Healthy` for 2xx, and a nil `Err`.
- **Results**: exactly one per endpoint, **sorted by `Endpoint`**, whatever order they
  finished in.
- **`CollectAll`**: scan everything; the returned error is nil (the results say who is
  sick).
- **`FailFast`**: the first endpoint to come back unhealthy stops the scan: nothing new
  starts, requests in flight are cancelled, and `Scan` returns soon after with an error that
  **names that endpoint** and wraps `ErrUnhealthy` (a bad status) or the request's error (a
  timeout or connection error). Endpoints that weren't scanned get a non-nil `Err`.
- **Overall deadline**: if `ctx` ends first, in either mode, in-flight requests are
  cancelled, nothing new starts, and `Scan` returns **within 100ms** with
  `context.Cause(ctx)`, still with one result per endpoint.
- When `Scan` returns, nothing it started is still running.

## Done when

- Your own tests, against an `httptest` server, cover the cap, a timeout, and both modes.
- `gofmt -l` lists nothing (outside `vendor/`) and `go vet ./...` is clean.
- `../verify.sh` exits 0. It needs the race detector (cgo and a C compiler); without them it
  exits 2.

`verify.sh` builds offline (`-mod=vendor`) and adds hidden tests that start a fake fleet
in-process with `net/http/httptest`. Each fake endpoint answers after a delay with a chosen
status, and the **server side** records how many requests were in flight at once, how many
arrived, and which were cancelled. The tests check the peak concurrency against your limit
(30 endpoints at Concurrency 5 must peak at 4-5 and take about 600ms), hung endpoints
against `PerHost`, a 400ms overall deadline in both modes, `FailFast` against a 500 and
against a timeout (in-flight requests must be cancelled, not waited for), sorting, and that
no connection or goroutine is left open afterwards.

## Rules

- No AI assistance. `go doc golang.org/x/sync/errgroup`, `go doc net/http`, `go doc context`
  and the tutorial are your references.
- Before writing `Scan`, write the fake server you'll test against (delay and status from
  the query string, an atomic in-flight counter with a peak). Record in `MY-NOTES.md` the
  peak you measured for your first version.
- Don't edit `verify.sh`, `starter/`, or `scan_test.go`.
