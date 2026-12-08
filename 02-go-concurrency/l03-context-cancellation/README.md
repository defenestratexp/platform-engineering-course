# l03 Context and cancellation: stopping work on purpose

By the end you can follow the rules for `context.Context`, derive contexts with
cancellation, deadlines and causes, tell `Canceled` from `DeadlineExceeded` from your own
reason, register cleanup with `AfterFunc`, detach work with `WithoutCancel`, propagate
cancellation through HTTP clients, HTTP servers and child processes, and write loops and
goroutines that stop promptly and leave nothing behind.

## Why it matters on a platform team

Every call a platform service makes goes somewhere that can be slow: the Kubernetes API, a
cloud API, a database, another team's service. Without deadlines, one stuck dependency ties
up goroutines, connections and memory until the pod falls over, and the failure cascades to
every caller. With them, work that nobody is waiting for anymore stops: the user went away,
the CI job was cancelled, the pod got SIGTERM. `context.Context` is how Go carries "stop
now, and here's why" through every layer, and almost every library you'll use takes one.

## Concepts

### What a context is

`context.Context` is an interface with four methods:

```go
Deadline() (deadline time.Time, ok bool) // when it will be cancelled automatically, if ever
Done() <-chan struct{}                   // closed when it's cancelled
Err() error                              // nil, context.Canceled or context.DeadlineExceeded
Value(key any) any                       // request-scoped values
```

Contexts form a **tree**. You start from a root, `context.Background()` (in `main`, a test,
the top of a request), and derive children with the `With...` functions. Each child wraps
its parent. **Cancelling a context cancels all its descendants**, never its parent or
siblings. Information flows down the call stack, never back up.

`Done()` is the l01 broadcast: a channel that is closed once, waking every goroutine that
selects on it. The context of `Background()` is never cancelled; its `Done()` returns nil,
which blocks forever (a nil channel). That's why `<-ctx.Done()` belongs inside a `select`.

`context.TODO()` is the same as `Background()` but says "this should take a context from
its caller; I haven't wired it yet". It shouldn't survive into production code.

### The rules

1. **Pass it as the first parameter, named `ctx`**: `func Fetch(ctx context.Context, id
   string) (*Item, error)`.
2. **Don't store it in a struct.** A context belongs to one operation (one request, one
   job). A struct usually lives longer. Store it and some calls run under a context that was
   cancelled long ago, or one that is never cancelled. The exception is a struct that *is*
   one operation, such as `http.Request`.
3. **Never pass a nil context.** Use `context.Background()` or `TODO()`.
4. **Values are for request-scoped data that crosses API boundaries**: a trace ID, a
   request ID, the authenticated user. Not optional parameters, not dependencies, not
   configuration. If a function needs it to do its job, make it a real parameter.
5. **Use an unexported key type** so no other package can collide with yours, and wrap the
   access in two functions:

```go
type ctxKey int

const requestIDKey ctxKey = iota

func WithRequestID(ctx context.Context, id string) context.Context {
	return context.WithValue(ctx, requestIDKey, id)
}

func RequestID(ctx context.Context) (string, bool) {
	id, ok := ctx.Value(requestIDKey).(string)
	return id, ok
}
```

A string key like `"request-id"` works until another package uses the same string. `go
vet` doesn't catch that; `staticcheck` warns about built-in key types.

### Cancelling: `WithCancel` and `WithCancelCause`

```go
ctx, cancel := context.WithCancel(parent)
defer cancel()
```

Calling `cancel` closes `ctx.Done()`, sets `ctx.Err()` to `context.Canceled`, and cancels
every context derived from `ctx`. It's safe to call more than once and from any goroutine.
**Always call it**, on every path: until you do, the parent keeps a reference to the child
(and a timer, for the deadline versions). `go vet`'s **lostcancel** check flags a cancel
function that is never called.

`ctx.Err()` only says *that* it was cancelled. `WithCancelCause` (Go 1.20) lets you say
*why*:

```go
ctx, cancel := context.WithCancelCause(parent)
defer cancel(nil)
// ...
cancel(fmt.Errorf("stage %q failed: %w", name, err))
// anywhere below:
context.Cause(ctx) // that error; ctx.Err() is still context.Canceled
```

Only the **first** cause sticks; later calls are ignored. `context.Cause(ctx)` returns the
cause of the nearest cancelled ancestor, so a child cancelled because its parent was returns
the parent's cause. For a context that isn't cancelled, `Cause` is nil; for one cancelled
without a cause, it equals `Err()`.

### Deadlines: `WithTimeout`, `WithDeadline`

```go
ctx, cancel := context.WithTimeout(parent, 2*time.Second) // or WithDeadline(parent, t)
defer cancel()
```

When the time comes, the context is cancelled with `context.DeadlineExceeded`. Two
properties make deadlines compose:

- **A child can't outlive its parent.** A child with a 30s timeout under a parent with 2s
  left is cancelled at 2s. A shorter child timeout is how you **budget**: give one
  downstream call 500ms of a 2s request and keep time in reserve.
- **Deadlines travel.** `ctx.Deadline()` tells a callee how long it has, and gRPC sends the
  remaining time to the server, which gets a context with the same deadline.

`WithTimeoutCause` and `WithDeadlineCause` (Go 1.21) attach your own cause to the timeout,
so logs can say "inventory lookup exceeded its 500ms budget" instead of "context deadline
exceeded".

Telling outcomes apart: ask the **context** what kind of ending it was, and the cause why.
An error that came back from a library may carry either one, depending on the library.

```go
switch {
case errors.Is(ctx.Err(), context.DeadlineExceeded): // too slow: maybe retry, return 504
case errors.Is(ctx.Err(), context.Canceled):         // the caller gave up: don't retry, don't page
}
log.Printf("stopped: %v", context.Cause(ctx)) // the reason, if someone gave one
```

### Cleanup: `AfterFunc` and `WithoutCancel`

`context.AfterFunc(ctx, f)` (Go 1.21) runs `f` in its own goroutine once `ctx` is done,
and returns a `stop` function that unregisters it. Use it to make something that isn't
context-aware stop when the context does: close a connection, release a lock, cancel an
external job.

```go
stop := context.AfterFunc(ctx, func() { conn.Close() }) // unblocks a pending Read
defer stop()
n, err := conn.Read(buf)
```

`context.WithoutCancel(ctx)` (Go 1.21) returns a context that keeps the parent's **values**
but is **never cancelled** by it. Use it for work that must finish even though the request
that triggered it is over: writing the audit record, releasing a lease, flushing telemetry.
Give it a deadline of its own, or it can run forever:

```go
cleanupCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
defer cancel()
releaseLease(cleanupCtx, id)
```

### Propagating cancellation

Most of the time you don't handle cancellation yourself; you **pass the context** to
something that does.

- **HTTP clients**: build requests with `http.NewRequestWithContext(ctx, ...)`. When `ctx`
  ends, the request is aborted (even mid-body) and `client.Do` returns an error. That error
  wraps the context's **cause** on current Go (the Try it below shows it on 1.27), which is
  `ctx.Err()` when no cause was set. `http.Client.Timeout` is a separate, whole-request limit
  that knows nothing about your caller.
- **HTTP servers**: `r.Context()` is cancelled when the client disconnects, when the
  request is cancelled (HTTP/2), or when `ServeHTTP` returns. Pass it to everything the
  handler calls, so a client that hangs up stops the work it started. Middleware that adds
  a value or a timeout derives a new context and calls `next.ServeHTTP(w,
  r.WithContext(ctx))`.
- **Processes**: `exec.CommandContext(ctx, ...)` kills the process when `ctx` ends (module
  03 l05 covers process groups, `Cancel` and `WaitDelay`).
- **Signals**: `signal.NotifyContext(ctx, os.Interrupt, syscall.SIGTERM)` returns a context
  cancelled on Ctrl-C or SIGTERM. That's how a pod's termination notice becomes a clean
  shutdown: cancel the root, and everything below winds down.
- **Tests**: `t.Context()` (Go 1.24) is cancelled just before the test's cleanup runs.

### Handling cancellation in your own code

You handle it yourself in two places:

1. **Every blocking channel operation** in a goroutine that should stop gets a
   `case <-ctx.Done():`.
2. **Long loops** check `ctx.Err()` (or `context.Cause(ctx)`) every iteration, or every N
   iterations if an iteration is very cheap, and return early.

```go
func process(ctx context.Context, in <-chan Job, out chan<- Result) error {
	for {
		if err := ctx.Err(); err != nil { // don't start new work once we're stopping
			return context.Cause(ctx)
		}
		select {
		case <-ctx.Done():
			return context.Cause(ctx)
		case j, ok := <-in:
			if !ok {
				return nil
			}
			r, err := handle(ctx, j)
			if err != nil {
				return err
			}
			select {
			case out <- r:
			case <-ctx.Done():
				return context.Cause(ctx)
			}
		}
	}
}
```

Why the extra `ctx.Err()` check at the top? When `in` has data **and** `ctx` is done,
`select` picks at random (l01), so without it a cancelled loop can keep taking jobs.

### Stopping cleanly: the shape of a cancellable fan-out

"Stop" is only half of it; the other half is **knowing everything has stopped**. A function
that starts goroutines should not return until they have finished, so the caller can rely on
"when this returns, nothing of mine is running". The usual structure:

```go
func runAll(ctx context.Context, tasks []Task) error {
	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)

	var wg sync.WaitGroup
	for _, t := range tasks {
		wg.Go(func() {
			if err := t.Run(ctx); err != nil {
				cancel(err) // the first failure stops everyone else; its error is the cause
			}
		})
	}
	wg.Wait() // nothing of ours is running after this line
	if ctx.Err() != nil {
		return context.Cause(ctx) // the first failure, or the parent's reason
	}
	return nil
}
```

Note the order: **cancel, then wait, then return**. Returning before waiting leaks
whatever is still running; waiting without cancelling can take as long as the slowest task.
Resources a group of workers shares (a connection pool, a temp directory) are released
**after** the wait, never while a worker might still use them.

## Try it

A request with a budget, a cause, and a server that notices the client left:

```bash
mkdir -p /tmp/ctxtry && cd /tmp/ctxtry && go mod init example.com/ctxtry
cat > main.go <<'EOF'
package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"time"
)

func main() {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-time.After(2 * time.Second):
			fmt.Fprintln(w, "slow answer")
		case <-r.Context().Done():
			fmt.Println("server: client went away:", r.Context().Err())
		}
	}))
	defer srv.Close()

	budget := errors.New("inventory lookup exceeded its 300ms budget")
	ctx, cancel := context.WithTimeoutCause(context.Background(), 300*time.Millisecond, budget)
	defer cancel()

	req, _ := http.NewRequestWithContext(ctx, http.MethodGet, srv.URL, nil)
	start := time.Now()
	_, err := http.DefaultClient.Do(req)
	fmt.Printf("client: after %v: %v\n", time.Since(start).Round(10*time.Millisecond), err)
	fmt.Println("err is DeadlineExceeded?", errors.Is(err, context.DeadlineExceeded))
	fmt.Println("ctx.Err():", ctx.Err())
	fmt.Println("cause:", context.Cause(ctx))
	time.Sleep(100 * time.Millisecond) // let the server print
}
EOF
go run .
```

Expect the client to fail after about 300ms. On Go 1.27 the error from `Do` carries your
budget message (the cause), so `err is DeadlineExceeded?` prints `false`, while
`ctx.Err()` is still `context deadline exceeded` and the cause is your message. That's why
the kind of ending is best read from the context, not from the error. The server prints
`client went away: context canceled`: the client's deadline closed the connection, and the
server's request context noticed.

1. Change the timeout to 3 seconds. What do the client and server print now?
2. Replace `WithTimeoutCause` with `WithCancelCause`, start a goroutine that sleeps 100ms and
   calls `cancel(errors.New("operator abort"))`, and compare `err`, `ctx.Err()` and
   `context.Cause(ctx)`.
3. Change `ctx, cancel :=` to `ctx, _ :=`, delete `defer cancel()`, and run `go vet .`.
   Read the lostcancel message.
4. Add `context.AfterFunc(ctx, func() { fmt.Println("cleanup ran") })` before the request.
   When does it print?

`rm -rf /tmp/ctxtry` when done.

## Common mistakes

- **`context.Background()` deep in a call chain**: the caller's deadline and cancellation
  never reach the slow call. Thread `ctx` through.
- **Forgetting `cancel`**: a resource leak until the parent is done. `go vet` reports `the
  cancel function is not used on all paths (possible context leak)`.
- **Returning `ctx.Err()` when a cause was set**: the caller sees `context canceled` instead
  of the reason. Return `context.Cause(ctx)`.
- **`<-ctx.Done()` outside a `select`** on a context that can't be cancelled: blocks forever.
- **A timeout that stops the wait but not the work** (l01): pass the context *into* the
  work.
- **Returning before your goroutines finish**: work keeps running after the caller thinks
  it's over, and shared resources get released under it.
- **Storing a context in a long-lived struct**, or using one request's context for
  background work that outlives it (use `WithoutCancel` plus a timeout).
- **Values as hidden parameters**: a function that silently depends on `ctx.Value` is
  untestable and breaks when someone builds a fresh context.

## Check yourself

1. A parent context has 2s left; you derive a child with `WithTimeout(parent, 10*time.Second)`.
   When is the child cancelled, and what is its `Err()`?
2. What's the difference between `ctx.Err()` and `context.Cause(ctx)` after
   `cancel(errBudget)` on a `WithCancelCause` context?
3. Why must every send in a cancellable goroutine be inside a `select` with
   `case <-ctx.Done()`?
4. A loop selects on `jobs` and `ctx.Done()`. After cancellation it still processes a few
   jobs. Why, and what's the fix?
5. A handler must write an audit record even if the client disconnects. Which context do you
   give the audit write, and why does it need its own timeout?
6. In a fan-out that stops on the first error, why "cancel, then wait, then return", and not
   "return as soon as the first error arrives"?

<details>
<summary>Answers</summary>

1. When the parent is cancelled, in 2s; a child can't outlive its parent. Its `Err()` is
   `context.DeadlineExceeded` (the parent's), and `Cause` is the parent's cause.
2. `ctx.Err()` is `context.Canceled`; `context.Cause(ctx)` is `errBudget`.
3. Without it, once the receiver stops receiving (because it was cancelled too), the send
   blocks forever and the goroutine leaks.
4. When both cases are ready, `select` picks at random, so it keeps choosing `jobs`
   sometimes. Check `ctx.Err()` before taking each job (and before starting each call).
5. `context.WithoutCancel(r.Context())`: it keeps the request's values (trace ID) but isn't
   cancelled when the client goes away. Without a timeout of its own, a stuck audit backend
   would hold that goroutine forever.
6. Returning early leaves the other goroutines running (a leak) with nobody to stop them,
   and anything released on return (a pool, a temp dir) disappears under them. Cancelling
   first makes them stop quickly; waiting makes "returned" mean "finished".

</details>

## Further reading

- *Learning Go*, 2nd ed. (Jon Bodner): ch. 14 (the context: values and key types,
  cancellation, `WithCancelCause`, deadlines, handling cancellation in your own code) and
  ch. 12 (the done-channel pattern).
- *Concurrency in Go* (Katherine Cox-Buday): ch. 4 (the done channel and the `context`
  package, including what belongs in context values) and ch. 5 (timeouts and cancellation:
  why to time out, preemptability, cancel-safe side effects).
- Package docs: [context](https://pkg.go.dev/context) (`WithCancelCause`, `AfterFunc`,
  `WithoutCancel`, `WithTimeoutCause`), [net/http](https://pkg.go.dev/net/http)
  (`NewRequestWithContext`, `Request.Context`), [os/exec](https://pkg.go.dev/os/exec)
  (`CommandContext`), [os/signal](https://pkg.go.dev/os/signal#NotifyContext).
- Go blog: [Go Concurrency Patterns: Context](https://go.dev/blog/context),
  [Contexts and structs](https://go.dev/blog/context-and-structs).
