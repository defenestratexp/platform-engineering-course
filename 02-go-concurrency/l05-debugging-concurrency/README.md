# l05 Debugging concurrency: races, leaks and deadlocks in a running program

By the end you can explain what the race detector does and what it can't see, read the
runtime's deadlock report, take a goroutine dump from a running process three different
ways, use pprof's goroutine, block and mutex profiles and an execution trace to find where
goroutines are stuck, and recognise the concurrency failures that show up most often in
production services.

## Why it matters on a platform team

The concurrency bugs that reach production are the ones tests didn't trigger: a leak that
grows by one goroutine per slow request, a deadlock that needs two particular endpoints to be
hit in the same millisecond, a race that corrupts a counter under real load. On a dashboard
they look like `go_goroutines` climbing for days, p99 latency going vertical while CPU drops
to zero, or a pod restarting with `fatal error: concurrent map writes`. Being the person who
can get a goroutine dump out of the pod and read it is a large part of being useful during an
incident.

## Concepts

### The race detector

`go test -race`, `go run -race` and `go build -race` compile the program with
instrumentation around every memory access and every synchronisation operation (channel
operations, mutexes, `WaitGroup`, atomics, `go` statements). At run time it keeps a record,
per memory location, of which goroutine last read and wrote it and at what logical time
(vector clocks, from the ThreadSanitizer library). When two accesses from different
goroutines touch the same location, at least one writes, and **no happens-before edge
connects them**, it reports a race with both stacks and where each goroutine was started:

```
WARNING: DATA RACE
Write at 0x00c000124018 by goroutine 8:
  main.(*Counter).Inc()
      /tmp/x/main.go:12 +0x44
Previous read at 0x00c000124018 by goroutine 7:
  main.(*Counter).Get()
      /tmp/x/main.go:16 +0x3c
Goroutine 8 (running) created at:
  ...
```

What that means for you:

- It finds races that **happen** during the run, in code that **executes**. No false
  positives, but plenty of false negatives: a race in an error path your test never takes is
  invisible. Tests that run code concurrently, with realistic interleavings, are what give
  it something to see. `-count=N` reruns help.
- It finds data races, not race conditions (l02), not deadlocks, not leaks.
- It costs roughly 5-10x memory and 2-20x CPU, so run it in CI and in load tests, not in
  production. It needs cgo and a C compiler on most platforms.
- A test that sees a race fails with `race detected during execution of test`; a program
  exits with status 66.

### Deadlocks the runtime can see, and the ones it can't

If **every** goroutine is blocked on something only another goroutine could unblock
(channels, mutexes, `WaitGroup`, `select {}`), the runtime stops the program:

```
fatal error: all goroutines are asleep - deadlock!

goroutine 1 [chan receive]:
main.main()
```

Useful in small programs and tests. In a server it **never fires**: the HTTP listener, the
netpoller and timers count as goroutines that could still wake up. Two handlers deadlocked
on each other's mutexes just sit there forever while the rest of the server keeps answering
health checks. A **partial deadlock** like that looks like requests to some endpoints
hanging, CPU near idle, and a growing number of goroutines in `[sync.Mutex.Lock]`.

### Goroutine dumps

A goroutine dump lists every goroutine with its state and stack. It answers "what is every
goroutine waiting for, and since when?". Three ways to get one:

1. **SIGQUIT.** `kill -QUIT <pid>` (or Ctrl-\ in the terminal) makes a Go program print every
   goroutine's stack to stderr and **exit** (status 2). Good for a process you're about to
   restart anyway. In Kubernetes, the dump lands in the container's log
   (`kubectl logs --previous`).
2. **`net/http/pprof`.** Importing it (or registering its handlers on your mux, as the
   challenge service does) serves `/debug/pprof/`. Without stopping the process:
   - `curl 'http://HOST/debug/pprof/goroutine?debug=1'` groups goroutines with **identical
     stacks** and prints a count for each group. A leak shows up as one stack with a count in
     the thousands.
   - `curl 'http://HOST/debug/pprof/goroutine?debug=2'` prints every goroutine in the same
     format as a panic, including how long it has been blocked:
     `goroutine 4012 [chan send, 7 minutes]:`.
   - `go tool pprof http://HOST/debug/pprof/goroutine` opens the same data interactively
     (`top`, `list FUNC`, `traces`, `web`).
3. **From code**: `runtime.Stack(buf, true)` or `pprof.Lookup("goroutine").WriteTo(w, 2)`,
   for example in a test that fails with "leaked goroutines" and wants to show them.

Reading a dump: the state in brackets is the key. `[chan send]` / `[chan receive]` /
`[select]` is waiting on a channel; `[sync.Mutex.Lock]` or `[sync.RWMutex.Lock]` is waiting
for a lock; `[sync.WaitGroup.Wait]` is waiting for other goroutines; `[IO wait]` is a
network read (normal for an idle connection); `[sleep]` is a timer. Then read the top frames
of **your** code in each stack: the line it is blocked on, and the line where it was created
(`created by ...`).

Never expose `/debug/pprof` on a public listener. Serve it on a separate admin port or
behind authentication, and reach it with `kubectl port-forward`.

### Profiles for waiting: block and mutex

CPU profiles show where time is **spent**; concurrency problems are usually about time spent
**waiting**. Two profiles record that, and both are off by default:

- **Block profile**: where goroutines blocked on channels, `select`, mutexes and `WaitGroup`,
  and for how long. Turn it on with `runtime.SetBlockProfileRate(rate)` (1 records every
  event; in production use a sampling rate). Read it at `/debug/pprof/block`.
- **Mutex profile**: which `Unlock` calls made others wait, so it points at the **holder** of
  a contended lock. Turn it on with `runtime.SetMutexProfileFraction(n)` (1 records every
  event). Read it at `/debug/pprof/mutex`.

```bash
go tool pprof -top http://localhost:8080/debug/pprof/block
go tool pprof -top http://localhost:8080/debug/pprof/mutex
```

`go tool pprof` keeps a copy of every profile it fetches under `$HOME/pprof` (set
`PPROF_TMPDIR` to put them elsewhere), which is handy for comparing before and after.

They show contention, not deadlock: a goroutine stuck forever has not finished blocking, so
its wait is never recorded. For a deadlock, the goroutine dump is the tool.

### Execution traces

`runtime/trace` records **events**: every goroutine creation, block, unblock, syscall, GC
and scheduling decision, with timestamps. `go tool trace` turns that into a timeline in the
browser, plus summary pages (goroutine analysis, synchronisation blocking profile,
scheduler latency). Capture a few seconds from a running server:

```bash
curl -o trace.out 'http://localhost:8080/debug/pprof/trace?seconds=5'
go tool trace trace.out
```

or from a test with `go test -trace=trace.out`. A trace answers questions a profile can't:
"which goroutine was holding things up at the moment latency spiked?", "are goroutines
waiting for a P (scheduler latency) or for a lock?". Since Go 1.25, `trace.FlightRecorder`
keeps the last few seconds of trace in memory so a program can save it **after** something
goes wrong.

### What production concurrency failures look like

| Failure | Typical cause | What you see | How to find it |
|---|---|---|---|
| **Slow goroutine leak** | a goroutine blocked forever on a send nobody receives (timeout pattern with an unbuffered result channel; a consumer that stops early) | `go_goroutines` and memory rise with traffic and never come down | goroutine profile `debug=1`: one stack with a huge count; compare two dumps a few minutes apart |
| **Lock-ordering deadlock** | goroutine A takes lock 1 then 2, goroutine B takes 2 then 1 | some endpoints hang forever, CPU idle, health checks still pass | `debug=2` dump: two (or more) goroutines in `[sync.Mutex.Lock]`, each holding what the other wants; read which locks each stack already took |
| **Unbounded goroutine creation** | `go handle(x)` per incoming item with no limit | memory spike, scheduler latency, OOM kill under load | goroutine count tracking request rate; fix with a limit (l04) |
| **Lock contention** | a hot mutex held during slow work | latency rises with load while CPU stays low | mutex and block profiles |
| **Data race** | unsynchronised shared state | wrong numbers, rare crashes (`concurrent map writes`) | `-race` in tests and load tests |

The fix for lock ordering is a **global order**: every code path that needs both locks takes
them in the same order. Or restructure so no path needs two locks at once (copy what you need
under one lock, release it, then take the other). Document the order next to the locks.

### Testing for leaks and timing

- **Leak checks**: compare `runtime.NumGoroutine()` before and after the code under test,
  allowing a moment for goroutines to exit (poll; don't sleep a fixed time). Third-party
  `go.uber.org/goleak` does the same by inspecting stacks. Every hidden test in this module
  does a version of this.
- **Time in tests**: since Go 1.25, `testing/synctest` runs a test in a "bubble" with a fake
  clock that advances only when every goroutine in the bubble is blocked, so tests of
  timeouts run instantly and deterministically, and `synctest.Wait` waits until the bubble's
  goroutines are all blocked.
- **Exposing the count**: a service can export `runtime.NumGoroutine()` (Prometheus' Go
  collector does this as `go_goroutines`). Alert on its trend, not its value.

## Try it

A program with a deadlock that the runtime can't detect, and a dump that shows it:

```bash
mkdir -p /tmp/dumptry && cd /tmp/dumptry && go mod init example.com/dumptry
cat > main.go <<'EOF'
package main

import (
	"fmt"
	"log"
	"net/http"
	_ "net/http/pprof" // registers /debug/pprof/ on the default mux
	"sync"
	"time"
)

var a, b sync.Mutex

func one() {
	a.Lock()
	defer a.Unlock()
	time.Sleep(10 * time.Millisecond)
	b.Lock()
	defer b.Unlock()
}

func two() {
	b.Lock()
	defer b.Unlock()
	time.Sleep(10 * time.Millisecond)
	a.Lock()
	defer a.Unlock()
}

func main() {
	go one()
	go two()
	for i := range 50 {
		go func() { // a leak: nobody ever receives
			ch := make(chan int)
			ch <- i
		}()
	}
	fmt.Println("serving on 127.0.0.1:6060")
	log.Fatal(http.ListenAndServe("127.0.0.1:6060", nil))
}
EOF
go build -o dumptry . && ./dumptry &
sleep 1
curl -s 'http://127.0.0.1:6060/debug/pprof/goroutine?debug=1' | head -n 40
curl -s 'http://127.0.0.1:6060/debug/pprof/goroutine?debug=2' | grep -A10 'sync.Mutex.Lock'
kill $!
```

In the `debug=1` output, look for `50 @ ...` above a stack ending in `main.main.func1`: 50
goroutines parked at the same line, a leak. In `debug=2`, two goroutines are in
`[sync.Mutex.Lock]`, one in `main.one` and one in `main.two`. Read the line numbers: each is
blocked on the lock the other one holds. The runtime prints nothing: the HTTP server keeps
the program "alive".

1. Run it again in the foreground (`./dumptry`), and press Ctrl-\ after a few seconds. Find
   the same two goroutines in the dump on stderr.
2. Fix the lock order so `two` takes `a` first, and confirm both goroutines are gone from the
   dump.
3. With the server running, capture `curl -o trace.out
   'http://127.0.0.1:6060/debug/pprof/trace?seconds=2'` and open it with
   `go tool trace trace.out`. Find the goroutine analysis page.

`rm -rf /tmp/dumptry` when done.

## Common mistakes

- **Trusting a clean `-race` run** from tests that never ran anything concurrently.
- **Waiting for `all goroutines are asleep`** in a server: it never comes.
- **Restarting the pod before taking a dump**: the evidence is gone. Grab `debug=2` (or
  SIGQUIT into the logs) first.
- **Reading only the first goroutine** in a dump. Deadlocks need two; leaks show as counts.
- **Leaving block and mutex profiling off**, then wondering why the profiles are empty.
  Turn them on at startup with a sampling rate you can afford.
- **Fixing a lock-ordering deadlock by adding a timeout** around `Lock`: Go mutexes have
  none, and the real fix is a consistent order.
- **Exposing pprof publicly**: it reveals internals and lets anyone trigger expensive
  profiles.

## Check yourself

1. Why can the race detector miss a real race, and what makes it more likely to catch one?
2. A server's p99 latency for two endpoints goes to infinity while CPU drops and `/healthz`
   keeps answering. What do you suspect, and which artefact do you collect first?
3. What's the difference between `goroutine?debug=1` and `goroutine?debug=2`, and which do
   you use to spot a leak?
4. Why does the block profile not show a goroutine that is deadlocked forever?
5. Two functions each need locks `inv` and `audit`. What rule prevents a lock-ordering
   deadlock, and what is an alternative that avoids holding both?
6. How would you write a test that fails when a function leaks goroutines, using only the
   standard library?

<details>
<summary>Answers</summary>

1. It only sees accesses that actually happen during the run, in the interleaving that
   actually occurred; a race on a path the test didn't execute is invisible. Tests that run
   the code from many goroutines at once, realistic load, and `-count` reruns all help.
2. A partial deadlock (or a lock held during something that never returns). Collect a
   goroutine dump, `/debug/pprof/goroutine?debug=2`, before restarting anything.
3. `debug=1` groups goroutines with identical stacks and shows a count per group; `debug=2`
   prints every goroutine individually with its state and how long it has waited. `debug=1`
   makes a leak obvious (one stack, a huge count).
4. The block profile records a wait when it ends, with its duration. A goroutine that never
   unblocks never finishes waiting, so it's never recorded. Use the goroutine dump.
5. A global lock order: every path that takes both takes them in the same order. Or don't
   hold both: copy what you need under one lock, release it, then take the other.
6. Record `runtime.NumGoroutine()` before, run the code, then poll for up to a second or
   two until the count is back to the baseline; fail (printing `runtime.Stack(buf, true)`)
   if it isn't.

</details>

## Further reading

- *Learning Go*, 2nd ed. (Jon Bodner): ch. 12 (deadlock errors, goroutine leaks) and the
  race detector section of the testing chapter (ch. 15).
- *Concurrency in Go* (Katherine Cox-Buday): ch. 1 (deadlock and the Coffman conditions,
  livelock, starvation), ch. 6 (the runtime scheduler: G, M, P and work stealing) and
  Appendix A (reading goroutine errors, the race detector, pprof).
- [Data Race Detector](https://go.dev/doc/articles/race_detector) and the Go blog's
  [Introducing the Go Race Detector](https://go.dev/blog/race-detector).
- [Diagnostics](https://go.dev/doc/diagnostics): profiling, tracing and debugging, with the
  runtime's environment variables.
- Package docs: [net/http/pprof](https://pkg.go.dev/net/http/pprof),
  [runtime/pprof](https://pkg.go.dev/runtime/pprof), [runtime/trace](https://pkg.go.dev/runtime/trace)
  (including `FlightRecorder`), [testing/synctest](https://pkg.go.dev/testing/synctest),
  [runtime.SetBlockProfileRate](https://pkg.go.dev/runtime#SetBlockProfileRate),
  [runtime.SetMutexProfileFraction](https://pkg.go.dev/runtime#SetMutexProfileFraction).
