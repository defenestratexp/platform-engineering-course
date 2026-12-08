# l03 Configuration, structured logging and error handling

By the end you can make a Go service configurable from the command line, log in a structured
format with `log/slog`, share dependencies with handlers without global variables, and route
every server error through one helper that logs the detail and tells the client nothing it
shouldn't know.

## Why it matters on a platform team

The same binary runs on a laptop, in CI and in three clusters, so anything that differs
between them (ports, addresses, credentials) has to come from outside the code. And when it
breaks at 3 a.m., the log is the only witness. A log line that a machine can parse can be
searched, counted and alerted on; a `fmt.Println` can't. Error responses matter too: a
stack trace in a 500 page is a free map of your internals for whoever triggered it.

## Concepts

### Flags

The `flag` package parses `-name=value` arguments:

```go
port := flag.Int("port", 8080, "port to listen on")
verbose := flag.Bool("v", false, "verbose output")
flag.Parse()
fmt.Println(*port, *verbose)
```

Each call returns a **pointer**. The value behind it is the default until `flag.Parse()`
runs, and the parsed value after. Read a flag before `Parse` and you silently get the
default. `-help` (or `-h`) prints every flag with its usage string and exits with status 0;
an unknown flag prints the same and exits with 2.

`flag.StringVar(&cfg.Addr, "addr", ":8080", "...")` writes into a variable you own instead,
which is handy when you collect settings in a struct.

Flags vs environment variables: flags are explicit, show up in `-help`, and fail loudly
when misspelled. Environment variables are what containers and Kubernetes make easy to
inject. A common compromise is a flag whose default is read from an environment variable.
Whichever you choose, read configuration **once**, in `main`, and pass values down.

### Structured logging with `log/slog`

`slog` separates the **logger** you call from the **handler** that decides the format and
destination:

```go
logger := slog.New(slog.NewTextHandler(os.Stdout, nil))
logger.Info("cache warmed", "entries", 4096, "took", 180*time.Millisecond)
logger.Error("upstream failed", "host", "api.example.com", "err", err)
```

```
time=2026-04-02T10:15:00.000Z level=INFO msg="cache warmed" entries=4096 took=180ms
time=2026-04-02T10:15:01.000Z level=ERROR msg="upstream failed" host=api.example.com err="dial tcp: connection refused"
```

Swap in `slog.NewJSONHandler` and every line becomes a JSON object; the calling code
doesn't change. The message is a constant; the variable parts go in key/value pairs, so you
can search for `msg="upstream failed"` and group by `host`.

There is no `slog.Fatal`. If start-up can't continue, log at `Error` and call `os.Exit(1)`
yourself. Remember that `os.Exit` ends the process immediately: deferred functions don't
run. Keep `main` small, or have it call a `run() error` function that returns, so that
cleanup in `defer` still happens.

### Dependency injection without a framework

Handlers need shared things: the logger now, a database pool and templates later. Globals
make them hard to test and easy to misuse. The usual Go answer is a struct that holds the
dependencies, with handlers as methods on it:

```go
type api struct {
	log   *slog.Logger
	clock func() time.Time
}

func (a *api) status(w http.ResponseWriter, r *http.Request) {
	a.log.Info("status requested")
	fmt.Fprintln(w, a.clock().Format(time.RFC3339))
}
```

`a.status` is a **method value**: it has the receiver bound in, so it has the signature of
a `HandlerFunc` and can be registered directly with `mux.HandleFunc("GET /status",
a.status)`. In a test you build an `api` with a discard logger and a fake clock.

The same struct is a good home for a method that builds the whole route table and returns
it as one `http.Handler`. `main` then reads as: parse config, build dependencies, build the
handler, serve.

### One way to fail

Most handlers fail in one of two ways:

- **The server's fault** (a template didn't load, the database is down). Log everything
  useful (the error, the method, the URI) at `Error`. Send the client a generic `500` with
  the standard text and nothing else.
- **The client's fault** (bad input, unknown resource). Send the right 4xx status. There's
  usually nothing to log.

Put each in a helper and call it from every handler. You get consistent responses, one
place to add a request ID or a metric later, and no handler that forgets to log.

What must not reach the client: Go error strings (`open ./assets/...: no such file or
directory` tells an attacker your directory layout), stack traces, SQL, file paths.

## Try it

```go
package main

import (
	"errors"
	"flag"
	"log/slog"
	"net/http"
	"os"
)

type app struct{ log *slog.Logger }

func (a *app) fail(w http.ResponseWriter, r *http.Request, err error) {
	a.log.Error("request failed", "err", err, "method", r.Method, "uri", r.URL.RequestURI())
	http.Error(w, http.StatusText(http.StatusInternalServerError), http.StatusInternalServerError)
}

func (a *app) broken(w http.ResponseWriter, r *http.Request) {
	a.fail(w, r, errors.New("disk /var/data is full"))
}

func main() {
	addr := flag.String("addr", "localhost:8080", "listen address")
	flag.Parse()
	a := &app{log: slog.New(slog.NewJSONHandler(os.Stdout, nil))}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /broken", a.broken)
	a.log.Info("listening", "addr", *addr)
	err := http.ListenAndServe(*addr, mux)
	a.log.Error("server stopped", "err", err)
	os.Exit(1)
}
```

```bash
go run . -help                       # -addr string ... listen address
go run . -addr=localhost:9090 &
curl -i localhost:9090/broken        # 500, body "Internal Server Error"
# the log has {"level":"ERROR","msg":"request failed","err":"disk /var/data is full",...}
go run . -addr=localhost:9090        # second copy: ERROR server stopped ... address already in use
```

## Common mistakes

- **Reading a flag before `flag.Parse()`.** Always the default, no error.
- **`flag provided but not defined: -adr`.** A typo; the program exits 2 and prints usage.
  That's the behaviour you want.
- **Logging with `fmt.Printf` or the old `log` package in a service.** Lines without levels
  or keys can't be filtered or alerted on.
- **Putting the error in the response "to help debugging".** It helps the attacker more.
  Turn on detail for yourself with a debug flag later (l15), never by default.
- **`os.Exit` with defers in `main`.** They don't run. Files aren't flushed, pools aren't
  closed.
- **Routes scattered across `main`.** Hard to read, and impossible to hand to a test. Build
  them in one function that returns the handler.

## Check yourself

1. What value does `*addr` have before `flag.Parse()` runs?
2. Your log line is `logger.Info("user " + name + " logged in")`. What's wrong with it, and
   how would you write it?
3. Why can a method like `a.broken` be registered with `mux.HandleFunc`?
4. What should a client see when the server fails, and what should only the log see?
5. Name a setting you'd want from an environment variable rather than a flag, and say why.

<details>
<summary>Answers</summary>

1. The default given in the `flag.String` call.
2. The variable data is baked into the message, so you can't search for the event or group
   by user. Use `logger.Info("user logged in", "user", name)`.
3. A method value carries its receiver, so it is a `func(http.ResponseWriter,
   *http.Request)`, which is what `HandleFunc` takes.
4. The client: the status code and a generic message. The log: the error itself, the
   request method and URI, and anything else that helps you find the cause.
5. A secret such as a database password: flags appear in `ps` output and shell history,
   and orchestrators inject environment variables and mounted files easily. (l18 shows a
   third option: a secret expanded into the arguments by Kubernetes.)

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 3 (configuration, structured logging, dependency
  injection, centralised error handling, isolating routes).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 7 (methods, method values, dependency
  injection), ch. 13 (`log/slog` in the standard library chapter).
- [flag](https://pkg.go.dev/flag), [log/slog](https://pkg.go.dev/log/slog).
- Go blog: [Structured Logging with slog](https://go.dev/blog/slog).
- [The Twelve-Factor App: Config](https://12factor.net/config) (store config in the
  environment, and why).
