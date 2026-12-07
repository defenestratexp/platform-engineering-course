# l11 The standard library for ops: io, files, time, JSON, HTTP, slog

By the end you can stream data through `io.Reader`/`io.Writer` chains, read files line by
line, handle durations, deadlines and time zones correctly, encode and decode JSON the way
real APIs need, write an HTTP client that can't hang and doesn't leak connections, run a
small HTTP server with sane timeouts, and log structured JSON with `log/slog`.

## Why it matters on a platform team

Most platform tooling is "read something, call something over HTTP, write something": a
health checker, a config renderer, a webhook receiver, an exporter. Go's standard library
covers all of it without third-party packages, which keeps binaries small and audits short.
But a few defaults are dangerous for ops work. The default HTTP client has **no timeout**, a
response body you forget to close quietly leaks connections, and a log line nobody can parse
is a log line nobody alerts on.

## Concepts

### `io.Reader` and `io.Writer`: everything is a stream

```go
type Reader interface{ Read(p []byte) (n int, err error) }
type Writer interface{ Write(p []byte) (n int, err error) }
```

Files, network connections, HTTP bodies, gzip streams, buffers and hashes all implement one
or both. Because the interfaces are tiny, you build pipelines by wrapping:

```go
f, err := os.Open("audit.log.gz")
if err != nil {
	return err
}
defer f.Close()
zr, err := gzip.NewReader(f)                 // Reader -> decompressed Reader
if err != nil {
	return err
}
h := sha256.New()
n, err := io.Copy(h, io.LimitReader(zr, 64<<20)) // at most 64 MiB, into the hash
```

Nothing here loads the whole file into memory. Useful pieces: `io.Copy`, `io.LimitReader`
(stop after N bytes), `io.TeeReader` (read and copy somewhere else at the same time),
`io.MultiWriter` (write to several places), `io.Discard` (a writer that throws data away),
`bytes.Buffer` and `strings.Reader` (in-memory streams, great in tests).

The `Read` contract has a trap: a call can return `n > 0` **and** an error (including
`io.EOF`) at the same time. Process the `n` bytes first, then look at the error. `io.Copy`
and `io.ReadAll` handle this for you, which is one reason to prefer them.

### `bufio`: lines and buffering

```go
sc := bufio.NewScanner(r)
for sc.Scan() {
	line := strings.TrimSpace(sc.Text())
	// ...
}
if err := sc.Err(); err != nil {        // always check after the loop
	return err
}
```

A `Scanner` splits on newlines by default and drops the `\n` (and a `\r` before it). Its
default maximum token size is 64 KiB; a longer line stops the scan with
`bufio.Scanner: token too long`. Raise it with `sc.Buffer(make([]byte, 0, 64*1024), 1<<20)`.
`bufio.NewWriter` batches small writes; call `Flush` before closing, or the tail of your
output is lost.

### Files and paths

`os.ReadFile`/`os.WriteFile` for small files, `os.Open`/`os.Create` for streams.
`path/filepath` builds OS-correct paths (`filepath.Join`, `filepath.WalkDir`, `filepath.Glob`);
`path` (no `filepath`) is for slash-separated paths such as URLs. To replace a config file
safely, write to a temporary file in the **same directory**, `Sync`, `Close`, then
`os.Rename` over the old one: a rename within one file system is atomic, so readers see the
old file or the new one, never half of each.

`defer f.Close()` inside a loop defers every close until the function returns; with many
files you run out of file descriptors (`too many open files`). Move the loop body into its
own function.

### Time

- **Durations** are `time.Duration` (an `int64` of nanoseconds). Write `5 * time.Second`,
  parse user input with `time.ParseDuration("1m30s")`. A bare `5` is 5 nanoseconds.
- **Monotonic clock.** `time.Now()` carries a wall-clock reading *and* a monotonic one.
  `time.Since(start)` and `t2.Sub(t1)` use the monotonic reading, so NTP corrections or a
  manual clock change can't make a measured latency negative. Use them for elapsed time;
  never subtract Unix timestamps.
- **Comparing times**: use `t1.Equal(t2)`, not `==`, which also compares location and the
  monotonic reading.
- **Formats** use a reference time instead of `%Y`: `Mon Jan 2 15:04:05 MST 2006`. Prefer the
  constants: `t.UTC().Format(time.RFC3339)`. `01` is the month, `02` the day, `15` the 24-hour
  hour; swap them and you get plausible garbage.
- **Time zones**: store and log in UTC. Convert for humans with
  `loc, err := time.LoadLocation("Europe/Berlin")` and `t.In(loc)`. In a minimal container
  without tzdata, `LoadLocation` fails; `import _ "time/tzdata"` embeds the database.
- **Timer and Ticker**: `time.NewTimer(d)` fires once; `time.NewTicker(d)` fires repeatedly
  until you `Stop` it. For anything long-lived, use `NewTicker` and `defer t.Stop()`.
  `time.After` in a loop that runs often creates a timer per iteration.

### `encoding/json`

```go
type Release struct {
	Service  string            `json:"service"`
	Version  string            `json:"version"`
	Replicas int               `json:"replicas,omitempty"`
	Labels   map[string]string `json:"labels,omitempty"`
	Started  time.Time         `json:"started"`
	token    string            // unexported: never encoded
}
```

- Only **exported** fields are encoded. The tag sets the JSON name; without one the Go field
  name is used (`"Service"`). `omitempty` drops zero values (`0`, `""`, `nil`, empty
  map/slice), but **not** an empty struct such as a zero `time.Time`. Since Go 1.24,
  `omitzero` handles that case (it uses the type's `IsZero` method when there is one).
- Decoding ignores unknown fields by default. For config files, where a typo should be an
  error, use a `Decoder` with `DisallowUnknownFields()`.
- `json.Marshal`/`Unmarshal` work on whole byte slices. For streams (an HTTP body, a file of
  JSON lines) use `json.NewDecoder(r)` and `json.NewEncoder(w)`: they read and write
  incrementally, and `Decode` can be called in a loop for one object per line.
- Decoding into `map[string]any` turns every number into `float64`. Large IDs lose precision;
  call `dec.UseNumber()` or decode into a struct.

### The HTTP client: timeouts and bodies

```go
client := &http.Client{Timeout: 10 * time.Second}

resp, err := client.Get(url)
if err != nil {
	return err                              // no response: nothing to close
}
defer resp.Body.Close()
if resp.StatusCode != http.StatusOK {
	return fmt.Errorf("GET %s: %s", url, resp.Status)
}
body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
```

Three rules:

1. **Always set a timeout.** `http.Get`, `http.Post` and `http.DefaultClient` have *none*: a
   server that accepts the connection and never answers blocks your program forever.
   `Client.Timeout` covers the whole exchange: dial, TLS, waiting for headers, redirects,
   and reading the body. For finer control, `http.Transport` has `DialContext` (connect),
   `TLSHandshakeTimeout` and `ResponseHeaderTimeout`, but those do not cover a server that
   sends headers and then stalls the body. A per-request deadline can also come from
   `http.NewRequestWithContext` (contexts are module 02).
2. **Always close the body** when `err == nil`, even if you don't need it.
3. **Read it to the end** (or to your limit) before closing if you want the connection
   reused. The transport keeps a TCP connection for the next request only if the previous
   body was fully read and closed. Otherwise every request opens a new connection, and a busy
   checker runs out of ports or file descriptors.

A non-2xx status is **not** an error from `client.Do`: `err` is nil, and you must check
`resp.StatusCode` yourself. Redirects are followed automatically (up to 10).

Reuse one `http.Client` for many requests; it is safe for concurrent use and holds the
connection pool. Creating one per request throws the pool away.

### The HTTP server: also needs timeouts

```go
mux := http.NewServeMux()
mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/plain")
	fmt.Fprintln(w, "ok")
})
srv := &http.Server{
	Addr:              ":8080",
	Handler:           mux,
	ReadHeaderTimeout: 5 * time.Second,  // slow clients can't hold connections forever
	IdleTimeout:       60 * time.Second,
}
if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
	log.Fatal(err)
}
```

- Since Go 1.22 patterns can include the method and wildcards: `"GET /items/{id}"`, read with
  `r.PathValue("id")`.
- Use your own `ServeMux`, not the global `http.DefaultServeMux`: any imported package can
  register handlers on the global one (that is how `net/http/pprof` exposes itself).
- Set headers, then call `WriteHeader(code)`, then `Write`. The first `Write` sends a 200 if
  you haven't set a status; a later `WriteHeader` is ignored with a log warning.
- `srv.Shutdown(ctx)` stops accepting and waits for in-flight requests; `ListenAndServe`
  then returns `http.ErrServerClosed`, which is normal, not a failure.
- `net/http/httptest` gives you a real server on a random local port for tests
  (`httptest.NewServer`), and a fake `ResponseWriter` (`httptest.NewRecorder`). See l12.

### Structured logging with `log/slog`

```go
logger := slog.New(slog.NewJSONHandler(os.Stderr, &slog.HandlerOptions{Level: slog.LevelDebug}))
logger.Info("deploy finished", "service", "payments", "replicas", 6, "duration_ms", 8123)
// {"time":"2026-...","level":"INFO","msg":"deploy finished","service":"payments","replicas":6,"duration_ms":8123}
```

- A **handler** decides the format: `NewJSONHandler` for machines (log pipelines index
  every key), `NewTextHandler` for `key=value` lines.
- Key/value pairs after the message become fields. An odd number of them produces a
  `!BADKEY` field; `go vet` catches it. `slog.String("k", v)`, `slog.Int(...)` and
  `logger.LogAttrs(ctx, level, msg, attrs...)` are typed and allocate less.
- `logger.With("request_id", id)` returns a logger that adds the field to every line.
- The default level is `Info`; `Debug` lines are dropped unless the handler's `Level` allows
  them.
- `slog.SetDefault(logger)` also routes the old `log` package through it.

Pick one stream for machine output. A tool whose stdout is data (JSON lines for another
program) logs its diagnostics to stderr.

## Try it

A hanging server and a client with and without a timeout:

```bash
mkdir -p /tmp/stdtry/hang /tmp/stdtry/client && cd /tmp/stdtry && go mod init example.com/stdtry
cat > hang/main.go <<'EOF'
package main

import (
	"fmt"
	"net/http"
	"time"
)

func main() {
	http.HandleFunc("/hang", func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(time.Hour)
	})
	http.HandleFunc("/ok", func(w http.ResponseWriter, r *http.Request) { fmt.Fprintln(w, "ok") })
	http.ListenAndServe("127.0.0.1:8099", nil)
}
EOF
cat > client/main.go <<'EOF'
package main

import (
	"io"
	"log/slog"
	"net/http"
	"os"
	"time"
)

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	client := &http.Client{Timeout: 2 * time.Second}
	for _, u := range os.Args[1:] {
		start := time.Now()
		resp, err := client.Get(u)
		if err != nil {
			log.Warn("check", "url", u, "error", err.Error(), "latency_ms", time.Since(start).Milliseconds())
			continue
		}
		n, _ := io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
		log.Info("check", "url", u, "status", resp.StatusCode, "bytes", n, "latency_ms", time.Since(start).Milliseconds())
	}
}
EOF
go build -o hangsrv ./hang
./hangsrv &
sleep 1
go run ./client http://127.0.0.1:8099/ok http://127.0.0.1:8099/hang
```

Expect an `INFO` line for `/ok` and, after about two seconds, a `WARN` line for `/hang` with
`Client.Timeout exceeded while awaiting headers`. Then:

1. Replace `client.Get` with `http.Get` and run again. Press Ctrl-C after a while: that is the
   hour-long hang your cron job would have had.
2. Restore the client. Run it against `/ok` 50 times
   (`go run ./client $(for i in $(seq 50); do printf 'http://127.0.0.1:8099/ok '; done)`)
   while watching connections in another terminal:
   `ss -tn state established '( dport = :8099 )' | wc -l`. Then remove the `io.Copy` line,
   keep the `Close`, and compare.
3. Add `slog.Debug` somewhere and notice it doesn't appear. Make it appear.

`kill %1; rm -rf /tmp/stdtry` when done (the hanging server runs in the background).

## Common mistakes

- **`http.Get` or `http.DefaultClient` in production code**: no timeout; hangs forever on a
  half-dead server.
- **Not closing `resp.Body`**, or closing it without reading: connections leak or aren't
  reused; eventually `dial tcp: ... too many open files` or `cannot assign requested address`.
- **`defer resp.Body.Close()` before checking `err`**: `resp` is nil on error, so the deferred
  call panics.
- **Treating a 500 as success** because `err` was nil. Check `StatusCode`.
- **`io.ReadAll` on an unbounded body**: a misbehaving endpoint can return gigabytes. Wrap
  it in `io.LimitReader`.
- **`defer f.Close()` in a loop**, **`time.Tick` in a long-lived function**, **comparing
  `time.Time` with `==`**.
- **Lower-case struct fields** that never appear in JSON, or missing `omitempty`/`omitzero`
  where a zero value means "not set".
- **Logging to stdout from a tool whose stdout is data.**

## Check yourself

1. What does `http.Client{Timeout: 5 * time.Second}` cover that
   `Transport.ResponseHeaderTimeout` doesn't?
2. Your checker makes 1,000 requests to one host and opens 1,000 TCP connections. What two
   things should you look at?
3. Why measure latency with `time.Since(start)` rather than subtracting Unix timestamps?
4. A config file says `replcas: 3` (typo). How do you make decoding fail instead of silently
   ignoring it?
5. `json.Marshal` of a struct with `Started time.Time \`json:"started,omitempty"\`` still
   prints `"started":"0001-01-01T00:00:00Z"`. Why, and what fixes it?
6. Your server's `ListenAndServe` returned an error after you called `Shutdown`. Is that a
   failure?

<details>
<summary>Answers</summary>

1. The whole request: connecting, TLS, headers, redirects, and reading the body. The
   header timeout stops once headers arrive, so a server that stalls in the middle of the
   body still hangs you.
2. That every response body is closed, and that it's read to the end (or to a limit) before
   closing. Also that one `http.Client` is reused rather than created per request.
3. `time.Since` uses the monotonic clock, which never jumps. The wall clock can move
   backwards or forwards (NTP, manual changes), giving negative or huge latencies.
4. Decode with `dec := json.NewDecoder(r); dec.DisallowUnknownFields(); dec.Decode(&cfg)`.
5. `omitempty` doesn't treat structs as empty, and `time.Time` is a struct. Use `omitzero`
   (Go 1.24+), which calls `IsZero`, or make the field a `*time.Time`.
6. No. After `Shutdown` (or `Close`) it returns `http.ErrServerClosed`; check for that with
   `errors.Is` and treat it as a clean exit.

</details>

## Further reading

- *Learning Go*, 2nd ed. (Jon Bodner): ch. 13 (the standard library).
- Package docs: [io](https://pkg.go.dev/io), [bufio](https://pkg.go.dev/bufio),
  [time](https://pkg.go.dev/time) (see "Monotonic Clocks"),
  [encoding/json](https://pkg.go.dev/encoding/json), [net/http](https://pkg.go.dev/net/http),
  [log/slog](https://pkg.go.dev/log/slog).
- Go blog: [Structured Logging with slog](https://go.dev/blog/slog),
  [Routing Enhancements for Go 1.22](https://go.dev/blog/routing-enhancements).
- [A Guide to Writing slog Handlers](https://github.com/golang/example/tree/master/slog-handler-guide)
  (official Go examples repo).
