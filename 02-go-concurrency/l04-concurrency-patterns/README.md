# l04 Concurrency patterns: pipelines, pools, limits and backpressure

By the end you can build pipelines and fan-out/fan-in stages, bound concurrency with a
worker pool, a semaphore or `errgroup.SetLimit`, choose between `errgroup.WithContext` (stop
at the first error) and collecting every result, rate-limit with a ticker or a token bucket,
apply backpressure instead of queueing forever, and return ordered results from unordered
workers.

## Why it matters on a platform team

"Do this for every cluster / service / node" is half of platform tooling: check 400
services' health, query every region's quota, roll a config across a fleet. Done serially it
takes an hour; done with one goroutine per target it melts the API you're calling (and gets
your token throttled for everyone). The patterns here are the vocabulary for "as fast as
possible, but no faster than the thing on the other end can take", and for deciding what a
failure halfway through should mean.

## Concepts

### Pipelines and fan-out/fan-in

l01 built a **pipeline**: stages connected by channels, each closing its output when done,
every send selecting on a stop signal. Two shapes extend it:

- **Fan-out**: several goroutines read from the **same** input channel. Each item goes to
  exactly one of them. This is how a slow stage gets more throughput.
- **Fan-in**: several channels merged into one. The l01 recipe applies: one `WaitGroup`, one
  closer goroutine.

```go
func merge[T any](ctx context.Context, ins ...<-chan T) <-chan T {
	out := make(chan T)
	var wg sync.WaitGroup
	for _, in := range ins {
		wg.Go(func() {
			for v := range in {
				select {
				case out <- v:
				case <-ctx.Done():
					return
				}
			}
		})
	}
	go func() { wg.Wait(); close(out) }()
	return out
}
```

Fan-out loses order: workers finish at different speeds. More on that below.

### Bounding concurrency: three ways

"At most N at once" is the most important limit in this lesson. Three standard ways:

**A worker pool**: start N goroutines that range over a jobs channel. Concurrency is exactly
N, and goroutines are reused. Good for long streams of work.

```go
jobs := make(chan string)
var wg sync.WaitGroup
for range n {
	wg.Go(func() {
		for host := range jobs {
			check(ctx, host)
		}
	})
}
for _, h := range hosts {
	jobs <- h // blocks while all N workers are busy: that's the limit
}
close(jobs)
wg.Wait()
```

**A semaphore**: one goroutine per task, but each must acquire one of N slots first. A
buffered channel is a semaphore (l01's happens-before rule for capacity C is exactly what
makes it correct):

```go
sem := make(chan struct{}, n)
for _, h := range hosts {
	sem <- struct{}{} // acquire: blocks while n are held
	wg.Go(func() {
		defer func() { <-sem }() // release
		check(ctx, h)
	})
}
wg.Wait()
```

Acquiring in the loop (not inside the goroutine) matters: it keeps the number of goroutines
bounded too, not just the number doing work. `golang.org/x/sync/semaphore` offers a weighted
version (`Acquire(ctx, weight)`) whose acquire can be cancelled by a context, for tasks of
different sizes.

**`errgroup` with `SetLimit`**, which wraps the semaphore pattern and adds error handling.
It's the usual choice for "do these N things, at most K at a time".

### `errgroup` in depth

`golang.org/x/sync/errgroup.Group` is a `WaitGroup` that also collects the **first** error:

```go
var g errgroup.Group
g.SetLimit(10)
for _, h := range hosts {
	g.Go(func() error { return check(ctx, h) })
}
err := g.Wait() // waits for all of them; returns the first non-nil error
```

What each piece does, precisely:

- **`g.Go(f)`** blocks while the limit is reached, then starts `f` in a goroutine. Because it
  blocks, the loop itself is throttled, and tasks start in loop order.
- **`g.TryGo(f)`** never blocks: it starts `f` only if a slot is free and reports whether it
  did. Use it to **shed load** ("we're at capacity; return 429") instead of queueing.
- **`g.SetLimit(n)`** must be called before any `Go`. A zero `Group` has no limit.
- **`g.Wait()`** waits for every function, then returns the first error. Errors after the
  first are dropped; if you need all of them, record each one yourself (in a results slice
  indexed by task, so no lock is needed) and return nil from `f`.
- **`errgroup.WithContext(ctx)`** returns a group and a derived context that is cancelled
  **the first time a function returns an error** (with that error as its
  `context.Cause`), or when `Wait` returns. Pass that context to the tasks so the others
  stop early. Two traps: the derived context is dead after `Wait`, so don't use it
  afterwards; and the loop that calls `g.Go` should check it too, or it keeps starting
  tasks that will immediately fail.

```go
g, gctx := errgroup.WithContext(ctx)
g.SetLimit(10)
for _, h := range hosts {
	if gctx.Err() != nil {
		break // something failed: start nothing new
	}
	g.Go(func() error { return check(gctx, h) })
}
if err := g.Wait(); err != nil {
	return err
}
```

Stop at the first error, or collect everything? It's a policy decision, and the code should
make it explicit:

- **Fail fast** (`WithContext`): a preflight check, a deploy where one failure means the
  change is bad, a request that needs every part to answer.
- **Collect all** (plain `Group`, errors stored per task): a health report, an inventory, a
  scan where one unreachable host is information, not a reason to stop.

### Ordered results from unordered workers

Workers finish in any order. To give results back in a stable order, don't sort a channel's
output by arrival time. Either:

- **Index**: allocate `results := make([]Result, len(inputs))` up front and have task `i`
  write only `results[i]`. Different elements of a slice are different memory locations, so
  no lock is needed, and `Wait` (or `wg.Wait`) makes all the writes visible afterwards.
- **Sort at the end** by a key when the order is defined by the data (sorted by name),
  not by the input.

### Rate limiting: ticker vs token bucket

A concurrency limit caps how many requests are **in flight**. A rate limit caps how many
**start per second**. Fast responses with a concurrency limit of 10 can still be thousands of
requests a second. APIs publish both kinds of limit, so you sometimes need both.

**A `time.Ticker`** delivers a tick every interval: take one before each request and you get
an even rate with no bursts.

```go
tick := time.NewTicker(time.Second / 20) // 20 requests a second
defer tick.Stop()
for _, h := range hosts {
	select {
	case <-tick.C:
	case <-ctx.Done():
		return ctx.Err()
	}
	go check(ctx, h)
}
```

If nobody receives, a ticker drops ticks rather than queueing them, so a slow consumer
doesn't get a burst afterwards.

**A token bucket** holds up to B tokens and refills at R per second; each request takes one.
It allows bursts of up to B after a quiet period while keeping the average at R, which
matches how most APIs actually meter you. `golang.org/x/time/rate.Limiter` implements it:
`lim.Wait(ctx)` blocks until a token is available (or the context ends), `lim.Allow()`
answers immediately (for shedding). Use the ticker for a fixed pace in a simple loop, and
the token bucket for anything shared by many goroutines or anything that should absorb
bursts.

### Backpressure

**Backpressure** is a slow consumer pushing back on fast producers, so work waits **at the
source** instead of piling up in memory. Unbuffered and small-buffered channels give you
backpressure for free: a full channel blocks the sender. The anti-pattern is "make the buffer
huge" or "start a goroutine per incoming item": the system looks fine until the input rate
exceeds the output rate for long enough, and then memory grows until the process is
OOM-killed.

When you can't make the producer wait (an HTTP server can't pause the internet), the
alternative is **load shedding**: reject immediately with a 429 or 503 when at capacity
(`TryGo`, a `select` with `default` on a semaphore, `rate.Limiter.Allow`). A fast "no" is
better than a slow timeout, for you and for the caller's retry logic.

### Heartbeats, or-done and tee (concepts)

Three more patterns you'll see named in other material:

- **Heartbeat**: a long-running worker sends on a separate channel at an interval (or after
  each unit of work) so a supervisor can tell "slow" from "stuck" and restart it.
- **Or-done**: a wrapper that reads from a channel until it closes **or** a done channel
  closes, so consumers of a channel they don't control can still be stopped. It's the
  `select` with a done case from l01, packaged.
- **Tee**: one input copied to two outputs (send to both before taking the next value), for
  example to process a stream and archive it at the same time. Its speed is the slower
  consumer's.

They're worth knowing by name; you rarely need them as separate functions in Go code that
already threads a context everywhere.

## Try it

Measure what a concurrency limit does, with a fake fleet:

```bash
mkdir -p /tmp/pooltry && cd /tmp/pooltry && go mod init example.com/pooltry
go get golang.org/x/sync@v0.22.0
cat > main.go <<'EOF'
package main

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"time"

	"golang.org/x/sync/errgroup"
)

func main() {
	var inflight, peak atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := inflight.Add(1)
		defer inflight.Add(-1)
		for p := peak.Load(); n > p && !peak.CompareAndSwap(p, n); p = peak.Load() {
		}
		time.Sleep(100 * time.Millisecond)
		if r.URL.Path == "/host-13" {
			w.WriteHeader(http.StatusInternalServerError)
		}
	}))
	defer srv.Close()

	g, ctx := errgroup.WithContext(context.Background())
	g.SetLimit(5)
	start := time.Now()
	for i := range 50 {
		g.Go(func() error {
			req, _ := http.NewRequestWithContext(ctx, http.MethodGet, fmt.Sprintf("%s/host-%d", srv.URL, i), nil)
			resp, err := srv.Client().Do(req)
			if err != nil {
				return err
			}
			resp.Body.Close()
			if resp.StatusCode != http.StatusOK {
				return fmt.Errorf("host-%d: %s", i, resp.Status)
			}
			return nil
		})
	}
	err := g.Wait()
	fmt.Printf("err=%v elapsed=%v peak in flight=%d\n", err, time.Since(start).Round(10*time.Millisecond), peak.Load())
}
EOF
go run .
```

Expect `err=host-13: 500 Internal Server Error`, a peak of 5, and an elapsed time well under
the 1s that 50 requests at 5 at a time would take: once host-13 fails, the group's context
is cancelled, so the remaining requests fail at once (those errors come second
and are dropped).

1. Replace `errgroup.WithContext` with a plain `var g errgroup.Group` (and use
   `context.Background()` for the requests). Now how long does it take, and which error is
   returned?
2. Make it **collect all**: a `results := make([]error, 50)` slice, each task writing its
   own index and returning nil. Print how many failed.
3. Change `SetLimit(5)` to `SetLimit(50)`. What happens to the peak and the elapsed time?
   What would that do to a real API with a limit of 10 concurrent requests?
4. Replace `g.Go` with `if !g.TryGo(...) { skipped++ }`. How many are skipped, and when
   would you want that?

`rm -rf /tmp/pooltry` when done.

## Common mistakes

- **One goroutine per item with no limit**: fine for 10 items, an outage for 10,000.
- **Acquiring the semaphore inside the goroutine**: the work is bounded, but the number of
  goroutines isn't.
- **`errgroup.WithContext` but passing the parent context to the tasks**: the first error
  cancels nothing.
- **Using the errgroup context after `Wait`**: it's already cancelled; later calls fail
  with `context canceled`.
- **Expecting `Wait` to return every error**: it returns the first one only.
- **Ordering results by arrival** instead of by index or key.
- **A concurrency limit when the API meters requests per second** (or the reverse).
- **"Fixing" overload with a bigger buffer**: the queue just grows until the pod is killed.
  Push back or shed.
- **Unclosed response bodies**: each one keeps a connection (and its goroutines) busy, and
  the pool runs out.

## Check yourself

1. What's the difference between a worker pool and a semaphore, and when would you choose
   each?
2. Why does `errgroup.Group.Go` with `SetLimit` start tasks in loop order, and how do you
   stop starting new tasks after a failure?
3. You need every host's result even when some fail. How do you structure the `errgroup`
   code?
4. An API allows 10 concurrent requests and 50 per second. Your calls take 20ms. Which
   limit binds, and what do you implement?
5. Why do results written by index into a pre-allocated slice need no lock?
6. What is backpressure, and what do you do when you can't apply it?

<details>
<summary>Answers</summary>

1. A pool starts N long-lived goroutines that pull jobs from a channel; a semaphore starts
   one goroutine per task but lets only N run at once. Pools suit long streams and reuse;
   semaphores (and `errgroup.SetLimit`) suit a known list of tasks and read more simply.
2. `Go` blocks until a slot is free, so the loop advances one task at a time. Check the
   group's context (or your own stop condition) before each `Go` and `break`.
3. A plain `errgroup.Group` (or `WaitGroup`) with `SetLimit`, a `results` slice with one
   element per host, each task writing its own element (error included) and returning nil.
   Read the slice after `Wait`.
4. At 10 concurrent and 20ms each you could start up to 500 per second, so the 50/s rate
   limit binds. Implement both: a concurrency cap of 10 (so slow responses can't pile up)
   and a rate limiter at 50/s (a token bucket such as `rate.Limiter`, or a ticker).
5. Each element is a separate memory location written by exactly one goroutine, and
   `Wait` happens after every task returns, so the reads after it see the writes.
6. A slow consumer making fast producers wait (a full channel blocks the sender), so work
   queues at the source, not in memory. When the producer can't wait (incoming requests),
   shed load: reject fast with 429/503 when at capacity.

</details>

## Further reading

- *Learning Go*, 2nd ed. (Jon Bodner): ch. 12 (worker pools, backpressure with a buffered
  channel, `errgroup`) and ch. 14 (cancelling a group of goroutines).
- *Concurrency in Go* (Katherine Cox-Buday): ch. 4 (pipelines, fan-out and fan-in,
  or-done and tee, queuing and Little's Law) and ch. 5 (heartbeats, rate limiting and token
  buckets).
- Go blog: [Go Concurrency Patterns: Pipelines and cancellation](https://go.dev/blog/pipelines).
- Package docs: [errgroup](https://pkg.go.dev/golang.org/x/sync/errgroup) (`SetLimit`,
  `TryGo`, `WithContext`), [semaphore](https://pkg.go.dev/golang.org/x/sync/semaphore),
  [rate](https://pkg.go.dev/golang.org/x/time/rate), [time.Ticker](https://pkg.go.dev/time#Ticker).
