# l06 Concurrency at scale: confinement, errors, heartbeats, hedging, limits and healing

By the end you can make shared state safe by confining it instead of locking it, use the
or-done, tee and bridge helpers on channels you don't own, design how errors cross goroutine
and module boundaries, treat timeouts and cancellation as a property of the whole system,
add heartbeats to a long-running goroutine, hedge a request across replicas, enforce
per-second and per-minute limits together, supervise a worker so it is restarted when it
hangs, and read what the runtime scheduler is doing in a container.

## Why it matters on a platform team

l01-l05 are about getting one concurrent component right. This lesson is about the things
that only show up when a component runs for weeks next to hundreds of others: a scraper that
hangs at 3am and nobody restarts, a p99 that a single slow replica owns, a fleet tool that
respects the per-second quota and still gets throttled by the per-minute one, an error that
says `EOF` with no hint of which cluster it came from. Kubernetes gives you some of this for
containers (liveness probes, restarts, retries at the load balancer); a long-running Go
process needs the same ideas inside it.

## Concepts

### Confinement: safety without synchronisation

There are four ways to make concurrent code safe. Two need synchronisation (a mutex, or
handing values over a channel); two need none:

- **Immutable data.** If nobody writes it after it's shared, any number of goroutines can
  read it. Pass copies, or values that are never modified (a parsed config swapped in whole,
  as in l02's `atomic.Pointer`).
- **Confinement.** Arrange things so that only one goroutine can ever reach the data.

**Ad hoc confinement** is a convention: "only the writer goroutine touches `buf`". Nothing
enforces it, and the next person to edit the file breaks it. **Lexical confinement** uses
scope so that breaking it doesn't compile:

```go
// The channel is created inside, so only this goroutine can send on it or close it.
// Callers get a receive-only end.
func lines(ctx context.Context, r io.Reader) <-chan string {
	out := make(chan string)
	go func() {
		defer close(out)
		sc := bufio.NewScanner(r)
		for sc.Scan() {
			select {
			case out <- sc.Text():
			case <-ctx.Done():
				return
			}
		}
	}()
	return out
}

// Each worker gets its own sub-slice as a parameter. No two goroutines can reach the same
// element, so there is nothing to lock.
func checksumAll(chunks [][]byte, workers int) []uint32 {
	sums := make([]uint32, len(chunks))
	per := (len(chunks) + workers - 1) / workers
	var wg sync.WaitGroup
	for start := 0; start < len(chunks); start += per {
		end := min(start+per, len(chunks))
		wg.Go(func() { fill(sums[start:end], chunks[start:end]) })
	}
	wg.Wait()
	return sums
}
```

Code inside a confined scope can be written as if it were single-threaded, and the race
detector stays quiet without a single lock. l04's "write results by index" is the same idea.
Reach for confinement first; reach for a mutex when the data really is shared.

### Channels you don't own: or-done, tee and bridge

l04 named these. You need them as real functions when a channel comes from code you don't
control (a library, another team's package, an older API that takes no context) and so you
can't be sure it will close when you need to stop.

**Or-done** turns "range over `c` until it closes **or** I'm told to stop" into a plain
`range`:

```go
func OrDone[T any](ctx context.Context, c <-chan T) <-chan T {
	out := make(chan T)
	go func() {
		defer close(out)
		for {
			select {
			case <-ctx.Done():
				return
			case v, ok := <-c:
				if !ok {
					return
				}
				select { // the send needs a way out too
				case out <- v:
				case <-ctx.Done():
					return
				}
			}
		}
	}()
	return out
}

for ev := range OrDone(ctx, watcher.Events()) { ... } // stops with ctx even if Events never closes
```

**Tee** copies each value to two outputs, for example to apply a change and write it to an
audit log. Each value must reach **both** outputs before the next is read, in whichever order
the consumers are ready. Setting a delivered output to nil switches its case off (l01):

```go
func Tee[T any](ctx context.Context, in <-chan T) (<-chan T, <-chan T) {
	out1, out2 := make(chan T), make(chan T)
	go func() {
		defer close(out1)
		defer close(out2)
		for v := range OrDone(ctx, in) {
			a, b := out1, out2
			for a != nil || b != nil {
				select {
				case a <- v:
					a = nil
				case b <- v:
					b = nil
				case <-ctx.Done():
					return
				}
			}
		}
	}()
	return out1, out2
}
```

The cost: the slowest consumer sets the pace for both. A stuck audit writer stalls the
apply path, which is sometimes exactly what you want (no unaudited changes) and sometimes not.

**Bridge** flattens a channel *of channels* into one stream. It appears when a producer is
replaced over time and each instance hands over a fresh channel: a supervised worker that is
restarted (below), or a watch that is re-established after a disconnect. The consumer sees
one continuous stream:

```go
func Bridge[T any](ctx context.Context, streams <-chan <-chan T) <-chan T {
	out := make(chan T)
	go func() {
		defer close(out)
		for s := range OrDone(ctx, streams) {
			for v := range OrDone(ctx, s) {
				select {
				case out <- v:
				case <-ctx.Done():
					return
				}
			}
		}
	}()
	return out
}
```

Each helper costs a goroutine and a channel hop per value. Inside your own code, where every
channel already has a `ctx` case, you rarely need them.

### Errors across goroutine boundaries

A goroutine has no caller to return an error to, and a worker deep in a pipeline doesn't know
what an error *means* for the whole operation (retry? skip? stop everything?). So:

- **Errors travel with results.** Send a struct holding the value **and** the error, and let
  the code that started the work, which knows the whole picture, decide the policy (fail
  fast, an error budget of N failures, collect everything). A worker that logs and
  `continue`s leaves its caller blind. `errgroup` (l04) is one packaged policy: first error
  wins.
- **Wrap at module boundaries, not at every frame.** Where an error leaves your package (an
  exported function, a goroutine that reports to a parent), add what only you know: which
  cluster, which replica, which item, which attempt. `fmt.Errorf("cluster %s: %w", id, err)`
  or a typed error (`*ReplicaError{Replica: 2, Err: err}`) keeps the cause reachable with
  `errors.Is` and `errors.As`. Wrapping at every frame just repeats itself.
- **Several errors are one error.** When a fan-out fails in several places, `errors.Join`
  keeps all of them, and `errors.Is` finds each one.
- **Panics don't cross goroutines.** A panic in a goroutine you started can't be recovered
  by its parent; it kills the whole process (exit status 2). Recover only at a boundary
  that is designed to survive it, such as a supervisor, and turn the panic into an error
  with its stack.

Two kinds of error reach the top of a service. A **well-formed** error is one your code
produced on purpose and can describe ("cluster prod-eu-1: token expired; re-run login").
Anything else that arrives raw (`unexpected EOF`, `connection reset by peer`) is, from the
user's point of view, a **bug**: you didn't anticipate it. The top-level handler treats them
differently:

| | Logged | Shown to the user |
|---|---|---|
| Well-formed (your type, or a sentinel you defined) | the full chain, plus an ID | its message, plus the ID |
| Raw | the full chain, the stack, plus an ID | "unexpected error, quote ID abc123" |

Log everything, show little: raw errors leak hostnames, paths and internal structure, and a
request or trace ID is what lets someone find the full record. Each raw error you find in
the logs becomes a well-formed one, and the system's error messages improve one at a time.

### Timeouts and cancellation as a system property

l03 covered the mechanics. The design question is where timeouts belong and what a
cancellation leaves behind.

**Why time out at all.** Three reasons, and it's worth knowing which one applies:

- **Saturation.** A system that is full should say no at the edge rather than accept work
  it will finish too late. A request that is queued past its caller's deadline is pure waste.
- **Staleness.** Some answers expire: a health check result, a price, a lease. If you know
  the window, use a deadline. If you don't, let whoever knows cancel.
- **A backstop against deadlock.** A timeout on every blocking operation turns "stuck until
  someone restarts the pod" into "an error and a retry". That can turn a deadlock into a
  livelock (busy, no progress), which is still better: it shows up in metrics and logs.
  Treat a timeout that fires often as a bug report, not as normal operation.

**Preemptability.** A goroutine that checks `ctx` only between channel operations is only as
cancellable as its longest step. Decide how quickly it must stop (say 100ms), and make sure no
single piece of work between checks takes longer: pass `ctx` into the slow calls, and check
it inside long loops.

**Cancel-safe side effects.** If cancellation can land halfway through, half-done work is
what you get. Build results in memory and write shared state (a database row, a file, a
shared map) once, at the end, as briefly as possible. Then a cancelled operation leaves
nothing to roll back.

**Duplicates.** When a slow worker is replaced, or a request is retried or hedged, the
original may still deliver its result. Downstream must tolerate seeing it twice: make
handlers idempotent (applying the same thing twice is harmless), or keep the first and
discard the rest. Kubernetes controllers and most message queues assume at-least-once
delivery for exactly this reason.

### Heartbeats

A **heartbeat** is a signal a goroutine sends to say "still alive". It lets an observer tell
a goroutine that is slow from one that is stuck, which `ctx` alone can't. Two styles:

- **Interval heartbeats**: pulse every N, including while idle or waiting. A watcher that
  misses about two intervals knows something is wrong, quickly and deterministically.
- **Per-unit-of-work heartbeats**: pulse at the start of each item. Useful in tests: wait for
  the first pulse (proof the goroutine is running, however slow the scheduler is), then read
  the results, instead of guessing a sleep.

Rules that keep heartbeats from causing the problems they detect:

```go
pulse := func() {
	select {
	case beat <- struct{}{}: // beat has a buffer of 1
	default: // nobody listening, or a pulse already pending: drop it
	}
}
```

- **A pulse never blocks.** Nobody may be listening; a heartbeat that blocks is a new way to
  hang.
- **Pulses and results don't share a `select`.** If they did, a pulse could be chosen
  instead of the result send, and the result would be dropped or delayed.
- **Waiting is not hanging.** A worker legitimately blocked on a rate limiter for 40 seconds
  must keep pulsing while it waits, or its supervisor will kill it for being patient.
- **Alive is not making progress.** A livelocked goroutine can pulse forever. Where it
  matters, pulse after real progress (an item done), the way a good Kubernetes liveness
  probe checks "last successful reconcile was recent", not "the process answers".

### Replicated and hedged requests

Tail latency is usually one slow replica, one GC pause, one noisy neighbour. A **replicated
request** sends the same request to several replicas, keeps the first answer and cancels the
rest. A **hedged request** is the cheaper version: ask one replica, and only if it hasn't
answered within a **hedge delay** (typically around the p95 latency), ask another. Most
requests cost one call; the slow ones get a second chance.

It only helps when:

- every replica can actually serve the request (reads, or idempotent writes);
- the replicas fail **independently**: different hosts, zones, disks. Three replicas behind
  the same overloaded database stall together, and hedging just triples the load on it;
- you **cancel and wait for the losers**. A hedge that leaves the losers running multiplies
  the work and leaks goroutines.

A failure should start the next replica immediately rather than wait out the delay. And if
every replica fails, the caller deserves every error, not just the last one (`errors.Join`
of one wrapped error per replica). Watch the extra load: if hedges fire on 30% of requests,
the delay is too short or the backend is genuinely slow, and hedging is hiding it.

### Rate limiting with more than one tier

Why limit: to stay inside quotas you don't control (a cloud API's per-project limits), to
keep a runaway client from burning a budget or flooding logs, and to keep your own system
inside the load you've actually tested. Real limits are enforced by the **server**; a client
limiter's job is to avoid sending requests that would be rejected anyway.

APIs usually publish several limits at once: 10 per second **and** 600 per minute, or per
second per user **and** per day per project. A request may go only when **every** tier allows
it. Two ways to model a tier:

- **Token bucket** (l04, `golang.org/x/time/rate`): a bucket of `b` tokens refilled at `r` per
  second. It allows bursts, and its long-run average is `r`. But in any one window it can
  allow `b` plus whatever refilled during that window: a bucket with `b = 10` and `r = 10/s`
  can let through close to 20 requests in one second (10 at the start of the second, plus
  the 10 that refill during it). If the server counts "no more than 10 in any second", that
  client gets throttled.
- **Sliding window**: at most `N` grants in **any** span of length `T`. Keep the times of
  recent grants; a new one is allowed when fewer than `N` of them are inside the last `T`. It
  matches how servers that count requests per window see you. Watch out for **fixed** windows
  (counters that reset on the clock or at the first request): 10 at 0.99s and 10 at 1.01s is
  20 in 20ms, within the letter of "10 per window".

Combining tiers has two traps:

1. **All tiers or none.** If you wait on the per-second tier, take its slot, then block on
   the per-minute tier, the per-second slot is spent on a request that isn't happening. Check
   every tier and record the grant in all of them in **one** critical section.
2. **A caller that gives up takes nothing.** If `Wait` reserves a future slot and the
   caller's context is cancelled, that slot must be released, or a burst of timeouts quietly
   uses up the quota.

The total wait for a combined limiter is the **longest** single wait among the tiers, not the
sum, because the other tiers keep freeing slots in the meantime. client-go has the same
pieces under other names: `QPS` and `Burst` in `rest.Config` are a token bucket, and the
workqueue combines per-item exponential backoff with an overall bucket.

### Healing: stewards and wards

Some goroutines are meant to run forever: a scraper, a watch loop, a queue consumer. When one
hangs, the process still looks healthy, and nobody restarts it. A **steward** (supervisor)
fixes that for a **ward** (the worker):

1. Start the ward with **its own** cancellable context and **its own** heartbeat channel.
2. Reset a timer on every pulse. If the timer fires, the ward is hung: cancel its context
   with a reason ("no heartbeat for 5s") and start a fresh instance right away. Don't wait
   for the hung one to return first; a truly stuck goroutine might take a long time to
   notice.
3. If the ward returns an error or panics, restart it too (recovering the panic at this
   boundary is the whole point).
4. Count restarts, and **give up** after a budget, returning an error that says why the last
   instance died. Restarting forever just hides a crash loop.
5. Before the steward itself returns, wait for every instance it started.

Why "its own" matters: if every instance shared one heartbeat channel, a replaced instance
that is still winding down (a **zombie**) could keep pulsing and keep its broken successor
alive. Per-instance channels mean stale pulses are simply never read.

The design questions are the ones a pod has: a ward restarted from scratch **replays** its
input unless it saved its position; a **poison** input that crashes the ward every time causes
a crash loop unless it is skipped after N attempts; and a restart that happens instantly can
hammer a failing dependency (Kubernetes uses `CrashLoopBackOff` for this). The steward has
the same shape as a ward (context in, error out), so stewards can supervise stewards, as
Erlang's supervision trees do. When restarted wards each produce a new output channel, a
`Bridge` gives the consumer one stream.

### The runtime scheduler, for operators

l01 introduced G, M and P. What an operator needs on top of that:

**Work stealing.** Each P has its own run queue. A new goroutine goes to the P that created it
(usually into a "run next" slot, so it runs soon and on a warm cache); an idle P first checks
the global queue, then **steals** half of another P's queue. Owners work from one end and
thieves take from the other, so they rarely contend. The result is that goroutines are cheap
to create and spread across CPUs without you sizing thread pools. It does not make tiny work
free: one goroutine per microsecond of work is slower than a loop. Give each goroutine enough
work (a chunk, not an element).

**GOMAXPROCS and CPU limits.** GOMAXPROCS is the number of Ps: how many goroutines run Go code
at the same instant. Before Go 1.25 it defaulted to the node's CPU count, ignoring the
container's CPU limit, so a pod limited to 2 CPUs on a 64-core node ran 64 Ps, used its CFS
quota in the first few milliseconds of every 100ms period, and was **throttled** for the rest:
latency spikes that look like an application bug. Go 1.25+ reads the cgroup limit (and
follows changes to it). For services built with older toolchains, set `GOMAXPROCS` from the
limit (the Downward API's `resourceFieldRef` can inject it) or use `go.uber.org/automaxprocs`.
The metric to look at is `container_cpu_cfs_throttled_periods_total`.

**Blocking calls and threads.** Network I/O doesn't hold a thread: the netpoller parks the
goroutine. A blocking system call (some file I/O, a `read(2)` on a pipe) or a cgo call does:
the runtime hands its P to another thread so other goroutines keep running, and creates
threads as needed. A thread count that grows with load points at blocking syscalls or cgo.
The runtime stops the process when it reaches 10,000 threads (`debug.SetMaxThreads`).

**What to look at:**

| Question | Where |
|---|---|
| How many goroutines, and is the count trending up? | `go_goroutines` (Prometheus Go collector), `/sched/goroutines:goroutines` in `runtime/metrics` |
| Are goroutines waiting for a CPU (scheduler latency)? | `/sched/latencies:seconds` in `runtime/metrics`; the scheduler latency page in `go tool trace` |
| What GOMAXPROCS did the process pick? | `/sched/gomaxprocs:threads`, or `GODEBUG=schedtrace=1000` |
| Why are there so many threads? | the `threadcreate` profile at `/debug/pprof/threadcreate`; `schedtrace`'s `threads=` |

`GODEBUG=schedtrace=1000` prints a line every second to stderr: `gomaxprocs`, idle Ps, the
number of threads, the global run queue length, and each P's local queue length. Long local
queues with no idle Ps means more runnable goroutines than CPUs to run them.

## Try it

Watch goroutines that cost a thread and goroutines that don't:

```bash
mkdir -p /tmp/schedtry && cd /tmp/schedtry && go mod init example.com/schedtry
cat > main.go <<'EOF'
package main

import (
	"fmt"
	"runtime"
	"runtime/metrics"
	"runtime/pprof"
	"syscall"
	"time"
)

func report(label string) {
	s := []metrics.Sample{{Name: "/sched/gomaxprocs:threads"}, {Name: "/sched/goroutines:goroutines"}}
	metrics.Read(s)
	fmt.Printf("%-16s gomaxprocs=%d goroutines=%d threads-created=%d\n",
		label, s[0].Value.Uint64(), s[1].Value.Uint64(), pprof.Lookup("threadcreate").Count())
}

func main() {
	report("start")
	for range 200 {
		go time.Sleep(time.Hour) // parked on a timer: no thread
	}
	time.Sleep(100 * time.Millisecond)
	report("200 sleeping")

	var fds [2]int
	if err := syscall.Pipe(fds[:]); err != nil {
		panic(err)
	}
	for range 50 {
		go func() { // a blocking read(2) on a pipe nobody writes: one thread each
			buf := make([]byte, 1)
			syscall.Read(fds[0], buf)
		}()
	}
	time.Sleep(500 * time.Millisecond)
	report("50 in read(2)")
	fmt.Println("NumCPU:", runtime.NumCPU())
}
EOF
go build -o schedtry . && ./schedtry
GOMAXPROCS=2 ./schedtry
GODEBUG=schedtrace=250 ./schedtry 2>&1 | grep SCHED
```

Expect `gomaxprocs` equal to your CPU count (or the container's CPU limit), and the
goroutine count rising by 200 then 50. `threads-created` barely moves for the 200 sleepers
and jumps by about 50 for the readers. With `GOMAXPROCS=2` the first number changes and the
thread jump does not: blocked threads don't hold a P. In the `schedtrace` lines, watch
`threads=` jump while `idleprocs` stays equal to `gomaxprocs`: lots of threads, no work.

1. Replace the raw `syscall.Read` with a read from `os.Pipe()`'s reader. Does the thread
   count still jump? (Go puts `os.Pipe` file descriptors in non-blocking mode and uses the
   netpoller.)
2. Start 8 goroutines that spin in `for {}` loops for a second, with `GOMAXPROCS=2`, and run
   it with `schedtrace`. What happens to the local run queue lengths?
3. Put the `OrDone`, `Tee` and `Bridge` functions from this lesson in a file, feed `Tee` from
   a generator and read only one of its outputs. What happens, and how does cancelling the
   context get you out?

`rm -rf /tmp/schedtry` when done.

## Common mistakes

- **Ad hoc confinement** ("only the writer touches this") that someone breaks a year later.
  Make the compiler enforce it with scope and directional channel types.
- **Workers that log errors and carry on**: the caller can't apply a policy to errors it
  never sees.
- **Raw errors shown to users**: hostnames and paths leak, and nobody can find the matching
  log line without an ID.
- **A heartbeat send that blocks**, or that shares a `select` with the result send.
- **A supervisor with one heartbeat channel for every instance**: a zombie's pulses keep its
  hung replacement alive.
- **Restarting forever**: a crash loop that hides a poison input. Cap restarts and report the
  last reason.
- **Hedging without cancelling the losers**, or hedging across replicas that share the
  bottleneck.
- **Waiting on rate-limit tiers one after another**: a slot taken in one tier while blocked
  on another is wasted, and a cancelled waiter must give back what it held.
- **A token bucket configured with the server's per-window number** as both burst and rate:
  up to twice the limit in one window, then 429s.
- **Assuming GOMAXPROCS matches the pod's CPU limit** on a binary built before Go 1.25.

## Check yourself

1. Name the four ways to make data safe to use from several goroutines. Which two need no
   synchronisation, and what makes confinement "lexical"?
2. A supervisor restarts a ward that stopped pulsing. The old instance takes 2 seconds to
   notice its context is cancelled and keeps pulsing until then. What goes wrong if both
   instances share one heartbeat channel?
3. When does hedging a request reduce tail latency, and when does it make things worse?
4. An API allows 10 requests per second and 300 per minute, counted over sliding windows.
   Your client uses one token bucket with burst 10 and rate 10/s. Which limit will it break,
   and how?
5. Why must a combined limiter check and record every tier in one critical section?
6. A Go 1.22 service with `limits.cpu: 2` runs on a 32-core node and shows p99 spikes under
   moderate load while average CPU looks fine. What do you suspect, which metric confirms it,
   and what are two fixes?

<details>
<summary>Answers</summary>

1. Lock it (mutex), hand it over a channel, make it immutable, or confine it to one
   goroutine. Immutability and confinement need no synchronisation. Lexical confinement uses
   scope so that other goroutines can't reach the data at all: a channel created inside the
   producer and returned receive-only, or a sub-slice passed as a parameter.
2. The zombie's pulses are read as the new instance's heartbeat, so a new instance that hangs
   from the start isn't detected until the zombie stops pulsing (or never, if the zombie
   keeps going). Give each instance its own heartbeat channel and read only the current one.
3. When replicas can all serve the request and their slowness is independent (different
   hosts, zones, storage), so a second replica is likely to be fast when the first isn't. It
   makes things worse when replicas share the bottleneck (it multiplies load on the thing
   that's slow), when the losers aren't cancelled, or when the hedge delay is so short that
   most requests are sent twice.
4. Both, eventually. The per-minute one for sure: 10/s sustained is 600 per minute against a
   limit of 300. And the bucket allows a burst of 10 plus whatever refills in the next
   second, so close to 20 in some one-second windows. Use two sliding-window tiers (or
   choose bucket parameters so that burst plus refill per window stays under each limit).
5. Otherwise a request can take a slot in one tier and then block in another, wasting the
   first slot (and, if it's cancelled, possibly never giving it back). Checking and recording
   together means a grant counts against every tier or none.
6. GOMAXPROCS defaulting to 32 on a pre-1.25 binary: the process uses its CPU quota early in
   each CFS period and is throttled for the rest. `container_cpu_cfs_throttled_periods_total`
   rising confirms it. Fixes: rebuild with Go 1.25+, set `GOMAXPROCS=2` (from the Downward
   API), or use `automaxprocs`; also question whether the service needs a CPU limit at all.

</details>

## Further reading

- *Concurrency in Go* (Katherine Cox-Buday): ch. 4 (confinement, the or-channel, or-done,
  tee and bridge channels, errors travelling with results) for the first two sections;
  ch. 5 (error propagation, timeouts and cancellation, heartbeats, replicated requests, rate
  limiting, healing unhealthy goroutines) for most of this lesson; ch. 6 (work stealing,
  G/M/P, blocking syscalls) for the scheduler section. The book predates generics, `%w`,
  `errors.Join` and container-aware GOMAXPROCS: read its listings as sketches.
- Jeffrey Dean and Luiz André Barroso, "The Tail at Scale", *Communications of the ACM*,
  2013: where hedged requests come from.
- Go blog: [Working with Errors in Go 1.13](https://go.dev/blog/go1.13-errors),
  [Container-aware GOMAXPROCS](https://go.dev/blog/container-aware-gomaxprocs).
- Package docs: [errors](https://pkg.go.dev/errors) (`Join`, `Is`, `As`),
  [runtime/metrics](https://pkg.go.dev/runtime/metrics) (the `/sched/` metrics),
  [runtime](https://pkg.go.dev/runtime) (`GOMAXPROCS`, the `GODEBUG` scheduler settings),
  [runtime/debug](https://pkg.go.dev/runtime/debug#SetMaxThreads),
  [rate](https://pkg.go.dev/golang.org/x/time/rate).
- [Diagnostics](https://go.dev/doc/diagnostics) (execution traces, `GODEBUG`), and
  [GODEBUG settings](https://go.dev/doc/godebug).
