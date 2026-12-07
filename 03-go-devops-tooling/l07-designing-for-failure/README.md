# l07 Designing for failure: backoff, rate limits, breakers, and a big red button

By the end you can write a client that retries with exponential backoff and jitter, knows
which requests are safe to retry, uses idempotency keys, limits its own request rate, and
stops calling a failing dependency with a circuit breaker; and you can put automation
behind central safety checks and an emergency stop that fails closed.

## Why it matters on a platform team

Platform tooling touches everything, so its failures are rarely small. Some of the
largest cloud outages on record were made worse, or caused, by internal tools: a client
library that retried without backing off and saturated the network that monitoring
needed, or a decommissioning tool whose target filter quietly matched every machine
instead of a few. The defences in this lesson are cheap to write and are what reviewers
look for in any tool that talks to shared infrastructure.

## Concepts

### How things fail

- **Immediate**: the change breaks on startup or on first traffic. Canaries catch it (l05).
- **Gradual**: a leak, a queue that grows, a table that slowly hits a limit, until a
  *cliff* where adding hardware no longer helps.
- **Spectacular**: lots of things at once, usually because something amplified a small
  fault. The usual amplifiers are **retry storms** (every client retrying immediately and
  forever), **synchronised recovery** (every client coming back at the same instant), and
  **unbounded automation** (a tool with no limit on how much it may change).

**Blast radius** is how much a single fault can break. Most of this lesson is about
making it small: per client (backoff, breakers), per tool (rate limits, target limits),
and per organisation (central policy, emergency stop).

### Retries: only for the right errors, with backoff and jitter

A retry is a bet that the next attempt will work. It's a good bet for **transient**
failures: timeouts, connection resets, HTTP 429 (Too Many Requests), 502, 503, 504. It's a
bad bet for errors that will just happen again: 400, 401, 403, 404, 409, validation errors.
Retrying those only adds load and delay.

**Exponential backoff** waits longer after each failure: 100 ms, 200 ms, 400 ms, ... up to a
cap. That gives a struggling service room to recover. **Jitter** adds randomness so
clients that failed together don't retry together:

```go
// wait before attempt n+1 (n starts at 1): between d/2 and d, d = min(max, base*2^(n-1))
func backoff(n int, base, max time.Duration) time.Duration {
	d := min(max, base<<(n-1))
	return d/2 + rand.N(d/2+1) // math/rand/v2
}
```

That's "equal jitter": always at least half the delay, plus a random part. "Full jitter"
(a random value between 0 and *d*) spreads load even better but sometimes retries almost
immediately. Either is fine; *no* jitter is not.

Rules that go with it:

- **Cap the attempts and the total time.** Use a context deadline for the whole call.
- **Wait in a way that can be interrupted**: `select` on a timer and `ctx.Done()`, never
  `time.Sleep`.
- **Honour `Retry-After`.** A 429 or 503 may tell you how long to wait (seconds, or an
  HTTP date). Wait at least that long.
- **Retry in one layer only.** Three retries in the client library, three in your tool and
  three in the CI job is 27 attempts per failure, all aimed at a service that is already
  down. The usual place is the client closest to the call.
- **Re-send the whole request.** An `http.Request` body is a reader that the first attempt
  consumed. Build a new request (with a new `bytes.Reader`) for every attempt.

### Idempotency: which requests are safe to repeat

An operation is **idempotent** when doing it twice has the same effect as doing it once.
`GET`, `PUT` (replace with this) and `DELETE` are idempotent by definition in HTTP.
`POST` (create, charge, increment, run) generally isn't: if the first attempt reached the
server and only the *response* was lost, a retry creates a second order.

Two ways to make a non-idempotent operation safe to retry:

- **Idempotency keys.** The client generates a unique key for the *logical* operation
  (`order-7f3a...`), sends it in a header such as `Idempotency-Key` on every attempt, and
  the server records which keys it has already processed and returns the original result
  for a repeat. The key belongs to the operation, not the attempt: generate it once, before
  the first try.
- **Check, then act.** For infrastructure actions: before creating a DNS record, look
  whether it already exists with the right value; before copying a file, compare hashes.
  Terraform and Kubernetes controllers are this idea at scale: "make it so" instead of
  "do this".

So a client's rule is: retry idempotent requests; retry a `POST` only when it carries an
idempotency key the server honours; otherwise report the failure and let a human or a
reconciler decide.

### Rate limiting: a token bucket

A **token bucket** holds up to *burst* tokens and refills at *rate* tokens per second.
Each request takes a token; with none left, you wait. Short bursts are allowed, the
long-run average is capped.

`golang.org/x/time/rate` implements it:

```go
lim := rate.NewLimiter(rate.Limit(20), 5) // 20 per second, bursts of up to 5

if err := lim.Wait(ctx); err != nil { // blocks until a token is free, or fails early
	return err                         // if ctx would expire first
}
```

`Allow()` takes a token if there is one and never blocks (for dropping work instead of
queueing it), and `Reserve()` tells you how long you'd have to wait. One limiter shared by
all goroutines limits the whole client, which is the point: **every attempt, retries
included, takes a token**, so a retry loop can't exceed the rate either.

The hand-rolled version, if you want to see the mechanism, is a buffered channel of
capacity *burst* that a ticker refills, and callers receive from. Module 02 builds it.

For automation there are two different limits worth having, and they're easiest to
enforce in one central place:

- how often a **kind of workflow** may run (one disk-wipe job per hour), and
- how many **targets** one run may touch at once (at most two routers per region).

### Circuit breakers

Retries help with short blips. When a dependency is properly down, retrying every call
just keeps it down and makes your own callers wait. A **circuit breaker** notices and stops
calling for a while.

```
 CLOSED --(N consecutive failures)--> OPEN --(cooldown passes)--> HALF-OPEN
   ^                                    ^                            |
   |                                    +-------(trial fails)--------+
   |                                                                 |
   +----------------------------(trial succeeds)---------------------+
```

- **Closed**: normal. Count consecutive failures; any success resets the count.
- **Open**: after the threshold, refuse calls immediately with an error such as
  `ErrCircuitOpen`. Nothing goes over the network.
- **Half-open**: after the cooldown, let **one** trial request through (others are still
  refused). Success closes the breaker; failure opens it for another cooldown.

What counts as a failure matters: a 503 or a timeout is the dependency's fault; a 404 or a
400 is an answer, and shouldn't trip anything. **Jitter the cooldown** too, or a fleet of
clients will all send their trial request at the same moment.

Backoff and breakers combine: backoff spaces out the retries of one call, the breaker
watches all calls and cuts retries short once the dependency is clearly down. Libraries
exist (`github.com/sony/gobreaker`, `github.com/cenkalti/backoff`), and a service mesh
can do both as configuration, but you should be able to write and review the logic
yourself; it is a few dozen lines with a mutex.

### Central safety checks: "is this change allowed right now?"

Every one of the defences above lives in one client. The bigger lever is to run risky
automation through **one executor** that checks every request against policy before
anything happens:

```go
type Request struct {
	Workflow string   // "decommission", "kernel-upgrade"
	Targets  []string // hosts, clusters, regions
	Actions  []string // "drain", "wipe-disk", "reboot"
}

type Policy func(ctx context.Context, r Request) error

func maxTargets(n int) Policy {
	return func(_ context.Context, r Request) error {
		if len(r.Targets) > n {
			return fmt.Errorf("%s: %d targets, policy allows %d", r.Workflow, len(r.Targets), n)
		}
		return nil
	}
}

func check(ctx context.Context, r Request, policies []Policy) error {
	for _, p := range policies {
		if err := p(ctx, r); err != nil {
			return fmt.Errorf("refused: %w", err)
		}
	}
	return nil
}
```

Typical policies: a maximum number of targets (or sites, or regions) per request, an
allow-list of actions per workflow, change-freeze windows, "only one region at a time",
"the error budget isn't spent". The tool whose filter suddenly matched every machine
would have been refused by the first one. Keep policies small and in code; once a policy
file grows conditionals and loops, you have written an untested programming language.
Treat the request as read-only inside policies (a policy that edits the request can
weaken the very thing it checks).

### Emergency stop

During an incident, responders need to stop automation **now**, without reading the
source to find out how. An **emergency stop** is a central switch per workflow (a key in
a config store, a ConfigMap, a feature flag) that every run checks before it starts and
watches while it runs; when it flips, the run cancels its context.

It must **fail closed**: if the entry is missing, unreadable, malformed or the store is
unreachable, that counts as **stop**. A stop switch that defaults to "go" when something
is wrong does nothing in exactly the situation it was built for. And it works best when
it's built into the central executor, not left to each tool author to remember.

```go
// allowed reports whether workflow may run. Anything but an explicit "go" is a stop.
func allowed(statuses map[string]string, workflow string) bool {
	return statuses[workflow] == "go"
}
```

In Kubernetes-land the same idea appears as Argo CD sync windows, pausing an Argo Rollout,
or disabling auto-sync.

## Try it

A service that is down for two seconds, and twenty clients that keep retrying until it
answers. Standard library only:

```bash
mkdir -p /tmp/retrytry && cd /tmp/retrytry && go mod init example.com/retrytry
cat > main.go <<'GO'
package main

import (
	"context"
	"fmt"
	"math/rand/v2"
	"net/http"
	"net/http/httptest"
	"os"
	"sync"
	"sync/atomic"
	"time"
)

func main() {
	var hits atomic.Int64
	down := time.Now().Add(2 * time.Second) // the service is down for the first two seconds
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		if time.Now().Before(down) {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusOK)
	}))
	defer srv.Close()

	wait := noWait
	if len(os.Args) > 1 && os.Args[1] == "backoff" {
		wait = backoff
	}
	start := time.Now()
	var wg sync.WaitGroup
	for range 20 { // twenty clients, all failing at the same moment
		wg.Add(1)
		go func() {
			defer wg.Done()
			call(context.Background(), srv.URL, wait)
		}()
	}
	wg.Wait()
	fmt.Printf("all clients done after %v; the server saw %d requests\n", time.Since(start).Round(100*time.Millisecond), hits.Load())
}

// noWait retries immediately: a retry storm.
func noWait(n int) time.Duration { return 0 }

// backoff waits about 50ms, 100ms, 200ms ... capped at 1s, each time a random amount
// between half and all of that.
func backoff(n int) time.Duration {
	d := min(time.Second, 50*time.Millisecond<<(n-1))
	return d/2 + rand.N(d/2+1)
}

func call(ctx context.Context, url string, wait func(n int) time.Duration) {
	client := &http.Client{Timeout: time.Second}
	for n := 1; ; n++ {
		resp, err := client.Get(url)
		if err == nil {
			resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				return
			}
		}
		t := time.NewTimer(wait(n))
		select {
		case <-ctx.Done():
			t.Stop()
			return
		case <-t.C:
		}
	}
}
GO
go run .
go run . backoff
```

Expect something like `the server saw 83029 requests` for the first run (the number
depends on your machine; it's tens of thousands) and about `150` with backoff, with all
clients finishing within a second of the outage ending either way. Then:

1. Change `backoff` to return exactly `d` (no jitter) and print the time of each request
   on the server side for a few clients. Notice the requests arriving in waves.
2. Add a shared `rate.NewLimiter(50, 10)` (`go get golang.org/x/time/rate`) and call
   `lim.Wait(ctx)` before every request in `noWait` mode. Count requests again.
3. Give `call` a breaker: after 5 consecutive failures, stop sending for 500 ms. How many
   requests does the storm make now?

`rm -rf /tmp/retrytry` when done.

## Common mistakes

- **Retrying immediately, forever**: a retry storm. Always back off, cap the attempts and
  bound the total time.
- **Backoff without jitter**: synchronised waves of retries against a recovering service.
- **Retrying 4xx errors** (except 429): they won't change.
- **Retrying a `POST` that has no idempotency key**: duplicate orders, double charges, two
  VMs.
- **Generating a new idempotency key per attempt**: the server can't tell it's the same
  operation.
- **Reusing a consumed request body** on retry: the second attempt sends an empty body
  (or Go refuses: `http: ContentLength=25 with Body length 0`).
- **`time.Sleep` in the retry loop**: the caller's deadline and Ctrl-C are ignored.
- **A breaker that counts 404s as failures**, or that lets every caller through when
  half-open.
- **Retry loops at several layers.**
- **An emergency stop that fails open.**

## Check yourself

1. Why add jitter to exponential backoff, and what goes wrong without it?
2. Which of these may a client retry automatically: `GET /orders/7` after a timeout;
   `POST /orders` after a 503; `POST /orders` with an `Idempotency-Key` after a reset
   connection; `DELETE /orders/7` after a 502; `GET /orders/7` after a 404?
3. A rate limiter allows 10 requests/s. Your client makes 5 calls/s, and each call
   retries up to 3 times. During an outage, how many requests per second leave the
   client if retries share the limiter? If they don't?
4. Walk through the breaker states for: 5 failures (threshold 5), a call 100 ms later, a
   call after the cooldown that succeeds.
5. Why must an emergency stop treat "entry missing" as stop?
6. Where should a "no more than 20 targets per request" rule live, and why there?

<details>
<summary>Answers</summary>

1. Clients that failed at the same moment would otherwise retry at the same moments
   (all at +100 ms, all at +300 ms ...), hitting the recovering service in synchronised
   waves. Jitter spreads the retries out.
2. `GET` after a timeout: yes. `POST` after a 503 without a key: no. `POST` with a key
   after a reset: yes, with the same key. `DELETE` after a 502: yes, it's idempotent.
   `GET` after a 404: no, it's an answer, not a transient failure.
3. Shared: at most 10/s, whatever the retries want. Not shared: up to 20/s (5 calls ×
   4 attempts), double the limit you thought you had, at the worst possible moment.
4. Closed, counting failures; the 5th failure opens it. The call 100 ms later fails at once
   with `ErrCircuitOpen`, nothing sent. After the cooldown it's half-open; that call is the
   trial, it succeeds, and the breaker closes with the count reset.
5. Because in an incident the store might be down, the entry might have been deleted or
   corrupted, or the tool might be misconfigured. If any of those means "go", the switch
   doesn't work when it's needed. Only an explicit, valid "go" should allow a run.
6. In the central executor (or admission point) that every run passes through, so it
   applies to every tool, can't be forgotten by a tool author, and is tested once.

</details>

## Further reading

- *Go for DevOps* (John Doak, David Justice): ch. 16 (designing for chaos: backoff,
  breakers, rate limiting, idempotency, policy engines, emergency stop).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 14 (the context, for deadlines and
  cancellation).
- Package docs: [golang.org/x/time/rate](https://pkg.go.dev/golang.org/x/time/rate),
  [math/rand/v2](https://pkg.go.dev/math/rand/v2),
  [net/http](https://pkg.go.dev/net/http).
- [Exponential Backoff And Jitter](https://aws.amazon.com/blogs/architecture/exponential-backoff-and-jitter/)
  (AWS Architecture Blog) and the Amazon Builders' Library article
  [Timeouts, retries, and backoff with jitter](https://aws.amazon.com/builders-library/timeouts-retries-and-backoff-with-jitter/).
- Google SRE book: [Handling Overload](https://sre.google/sre-book/handling-overload/) and
  [Addressing Cascading Failures](https://sre.google/sre-book/addressing-cascading-failures/).
- [RFC 9110 §9.2.2, idempotent methods](https://www.rfc-editor.org/rfc/rfc9110#section-9.2.2)
  and §10.2.3, [Retry-After](https://www.rfc-editor.org/rfc/rfc9110#section-10.2.3).
