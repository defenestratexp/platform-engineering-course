# l01 Goroutines and channels: blocking, closing, `select`, and who waits for whom

By the end you can explain what the Go scheduler does with a goroutine, predict exactly when a
channel operation blocks, close channels safely when several goroutines write to them, use
nil channels and `select` to build loops that wait on several things at once, add timeouts
that don't leak, and say which operations "happen before" which.

## Why it matters on a platform team

Log shippers, metric scrapers, controllers and fan-out CLIs are all goroutines passing data
over channels. The failures are specific and repeatable once you know the rules: a program
that hangs on big inputs but not small ones (a channel nobody reads), a crash that says
`send on closed channel` once a week (two goroutines both closing), memory that creeps up
for days (goroutines blocked forever on a send). Every one of them comes from a rule in this
lesson.

## Concepts

### Goroutines and the scheduler

`go f(x)` evaluates `f` and `x` now, in the current goroutine, then starts running `f(x)`
concurrently and moves on immediately. There is no handle to join or kill it. A goroutine
ends only when its function returns (or the whole program exits). If you need to know when
it finished, it has to tell you: close a channel, send a value, or call `Done` on a
`sync.WaitGroup`.

A goroutine is not an OS thread. The runtime multiplexes many goroutines onto a few threads
with its own scheduler, usually described with three letters:

- **G**: a goroutine. Its state (stack, instruction pointer, what it's waiting on). Stacks
  start small (a few KB) and grow as needed, which is why a program can have 100,000 of
  them.
- **M**: a machine, meaning an OS thread that executes Go code.
- **P**: a processor, meaning the right to run Go code, plus a local queue of runnable Gs.
  There are `GOMAXPROCS` Ps, by default the number of CPUs available to the process. Since
  Go 1.25 that default also respects a container's CPU limit (a cgroup quota), so a pod with
  `limits.cpu: 2` on a 64-core node gets 2, not 64.

An M must hold a P to run Go code. When a G blocks on a channel, a mutex or a timer, the
scheduler parks it (it uses no CPU and no thread) and runs another G from the P's queue. When
a G makes a blocking system call, its M and the G stay in the kernel and the P is handed to
another M so other goroutines keep running. Network I/O doesn't block a thread at all: the
**netpoller** (epoll on Linux) parks the G until the socket is ready. An idle P **steals**
work from other Ps' queues. Since Go 1.14 a goroutine running a long loop is **preempted**
asynchronously, so one busy G can't starve the others.

What this means for you: goroutines are cheap, so start one per concurrent task, but they
are not free (each costs memory, and each blocked one holds whatever its stack references).
A goroutine that can never be woken up is a **leak**, and the runtime will never clean it up
for you.

### Channels and what "blocking" means

A channel is a typed, synchronised queue. `make(chan T)` is **unbuffered**;
`make(chan T, n)` has a buffer of `n` slots.

| Operation | Unbuffered | Buffered, cap n |
|---|---|---|
| `ch <- v` | blocks until a receiver takes `v` | blocks only while the buffer is full |
| `<-ch` | blocks until a sender offers a value | blocks only while the buffer is empty |

"Blocks" means the goroutine is parked: it stops at that line until another goroutine does
the matching operation. An unbuffered channel is a **rendezvous**: send and receive complete
together, so the sender knows the receiver has the value. A buffered channel decouples them
by up to `n` items, which smooths out bursts but does **not** fix a design where nobody ever
receives. A bigger buffer only makes that bug appear later, on bigger inputs.

`len(ch)` and `cap(ch)` exist, but `len` is stale the moment you read it. Don't make
decisions with it.

### Closing and ranging

`close(ch)` says "no more values will be sent". Receivers then get the remaining buffered
values, and after that the zero value immediately, forever. The two-value receive tells the
cases apart:

```go
v, ok := <-ch // ok is false once ch is closed and drained
```

`for v := range ch` receives until the channel is closed and drained, then ends. A range
over a channel that is never closed never ends.

The rules that cause most panics:

| On a ... | send | receive | close |
|---|---|---|---|
| nil channel | blocks forever | blocks forever | **panic** |
| open channel | as above | as above | ok |
| closed channel | **panic** | zero value, `ok == false` | **panic** |

So: **only a sender closes**, and only when no other goroutine can still send. With one
sender, it closes the channel (usually `defer close(out)`). With several senders, none of
them may close it. Give them a `sync.WaitGroup` and add one more goroutine whose only job is
to wait and then close:

```go
var wg sync.WaitGroup
for range workers {
	wg.Go(func() { // Go 1.25+: wg.Add(1) + go + defer wg.Done() in one call
		for job := range jobs {
			out <- process(job)
		}
	})
}
go func() {
	wg.Wait()
	close(out) // exactly once, after the last send
}()
```

Closing is a **broadcast**: every goroutine waiting to receive wakes up at once. That makes
a closed channel the standard "stop" signal, usually a `chan struct{}` named `done` (an
empty struct takes no memory; the value is never the point). `context.Context`'s `Done()`
is exactly this, as l03 shows.

### Directional channel types

`chan<- T` can only be sent to; `<-chan T` can only be received from. A bidirectional
channel converts to either implicitly. Use them in signatures to state ownership: the
function that creates a channel and returns `<-chan T` is the only one that can send to it
or close it, and the compiler enforces that.

```go
func Generate(done <-chan struct{}, n int) <-chan int // I own and close the output
func Drain(in <-chan int)                             // I only read; I can't close it
```

### `select`

`select` waits on several channel operations and runs the first that can proceed. If
several are ready, it picks **at random** (so no case can starve the others, and so you
can't rely on order).

```go
select {
case v := <-in:
	// got a value
case out <- next:
	// sent one
case <-done:
	return // asked to stop
}
```

Three things to know:

- **`default`** runs when no case is ready, which makes the `select` non-blocking. Useful
  for "try to send, otherwise drop and count it". In a loop, `default` turns a wait into a
  busy loop that burns a CPU: don't.
- **Every blocking send or receive in a goroutine that should be stoppable needs a `done`
  case.** A bare `out <- v` with no way out is how leaks happen.
- Random choice means that if `done` is closed and `in` also has data, either can win. When
  "stop" must win, check it first on its own:

```go
select {
case <-done:
	return
default:
}
```

### Nil channels: switching cases off

A receive from a nil channel blocks forever, so in a `select` a nil channel case can never
be chosen. Setting a channel variable to nil **disables** that case. Two classic uses:

- Merging two inputs until both are closed: when one closes, set it to nil and keep
  selecting on the other.
- A timer case that should only be armed sometimes: keep a `<-chan time.Time` variable that
  is nil while there's nothing to time.

```go
for a != nil || b != nil {
	select {
	case v, ok := <-a:
		if !ok {
			a = nil // a is finished; stop selecting on it
			continue
		}
		out <- v
	case v, ok := <-b:
		if !ok {
			b = nil
			continue
		}
		out <- v
	}
}
```

### Timeouts: `time.After` vs a timer

`time.After(d)` returns a channel that receives once after `d`. It's fine for a one-shot
wait:

```go
select {
case r := <-result:
	use(r)
case <-time.After(2 * time.Second):
	return errTimeout
}
```

Inside a loop it has a trap: **each iteration creates a new timer**. If the loop waits for
"`d` since the first item arrived", `time.After` measures "`d` since the last time round the
loop", and a steady trickle of items means it never fires. When the deadline belongs to
something other than the current iteration, create one `time.NewTimer(d)` when the deadline
starts, select on its `C`, and `Stop` it when you're done (or use a nil channel when no
deadline is running, as above). Since Go 1.23 (with `go 1.23` or later in `go.mod`) unused
timers are garbage collected even if never stopped, so the old advice about `time.After`
leaking memory no longer applies; the logic bug does.

The other timeout trap: a timeout stops you **waiting**; it does not stop the **work**. If
the worker sends its result on an unbuffered channel and you've already left, it blocks on
that send forever. Give the result channel a buffer of 1, or let the worker watch a `done`
channel, or both.

### Happens-before, briefly

Two goroutines touching the same variable with at least one write, and nothing ordering
them, is a **data race**, and the result is undefined (l02 covers this properly). The **Go
memory model** says which operations are ordered. The ones channels give you:

- A send on a channel **happens before** the corresponding receive completes.
- Closing a channel happens before a receive that returns because the channel is closed.
- For an unbuffered channel, the receive happens before the send completes.
- For a channel with capacity C, the k-th receive happens before the (k+C)-th send
  completes. (This is why a buffered channel works as a semaphore.)

In practice: whatever a goroutine wrote **before** sending (or closing) is visible to the
goroutine that received. A pipeline stage can fill a slice, send it, and never touch it
again, and the next stage can read it with no lock. Writing to it after the send is a race.

```go
batch := make([]Entry, 0, 100)
// ... fill batch ...
out <- batch    // everything written to batch so far is visible to the receiver
batch = nil     // start a new one; never append to the slice you sent
```

### Pipelines and `done`

A **pipeline** is a series of stages connected by channels; each stage is one or more
goroutines that receive from upstream, do work, and send downstream. The conventions that
keep pipelines from leaking (from the Go blog's pipelines article):

1. Each stage **closes its outbound channel** when all its sends are done.
2. Each stage keeps receiving until the inbound channel is closed, **or** it is told to
   stop.
3. Every send selects on a `done` channel, so when the consumer gives up, every stage can
   exit instead of blocking forever.

The consumer that stops early closes `done` (`defer close(done)`), and that single close
unblocks every stage.

## Try it

A deadlock, the runtime's detector, and a leak:

```bash
mkdir -p /tmp/chantry && cd /tmp/chantry && go mod init example.com/chantry
cat > main.go <<'EOF'
package main

import (
	"fmt"
	"runtime"
	"time"
)

func producer(n int) <-chan int {
	out := make(chan int)
	go func() {
		defer close(out)
		for i := range n {
			out <- i // no way out if nobody receives
		}
	}()
	return out
}

func main() {
	before := runtime.NumGoroutine()
	for range 100 {
		ch := producer(10)
		<-ch // read one value and walk away
	}
	time.Sleep(100 * time.Millisecond)
	fmt.Println("goroutines before:", before, "after:", runtime.NumGoroutine())

	ch := make(chan int)
	ch <- 1 // nobody will ever receive
	fmt.Println("unreachable")
}
EOF
go run .
```

Expect `goroutines before: 1 after: 101`: 100 producers are parked forever on `out <- i`.
Then `fatal error: all goroutines are asleep - deadlock!` from the unbuffered send in
`main`, followed by a dump showing `goroutine 1 [chan send]` and the 100 leaked producers,
also `[chan send]`. The detector only fires when **every** goroutine is blocked; in a server
with a listener or a timer running it never will, which is why l05 is about finding these by
other means.

1. Add a `done <-chan struct{}` parameter to `producer`, select on it in the send, and
   close it after reading one value. Run again: `after` should be back to 1.
2. Replace the last two lines of `main` with `ch := make(chan int, 1)`, `ch <- 1`,
   `fmt.Println(<-ch)`. Why does it work now?
3. Write a function that closes the same channel from two goroutines and read the panic
   text. Then send on a closed channel and compare.
4. Add `var nilch chan int` and a `select` with `case <-nilch:` and
   `case <-time.After(100 * time.Millisecond):`. Which case runs, and why?

`rm -rf /tmp/chantry` when done.

## Common mistakes

- **Unbuffered send with no receiver.** In `main` alone: `fatal error: all goroutines are
  asleep - deadlock!`. Anywhere else: a goroutine stuck in `[chan send]` forever.
- **"Fixing" a deadlock with a bigger buffer.** It works until the input is bigger than the
  buffer. Find who should be receiving.
- **Waiting for workers, then reading their results.** `wg.Wait()` before draining a results
  channel deadlocks as soon as the workers produce more results than the buffer holds.
  Drain concurrently, or have the workers accumulate under a lock.
- **Every worker closing the shared output.** `panic: close of closed channel` or
  `panic: send on closed channel`. One closer, after a `WaitGroup`.
- **A send with no `done` case** in a goroutine that should be stoppable: a leak when the
  consumer leaves early.
- **`default` in a `for`-`select`**: a busy loop at 100% CPU.
- **`time.After` in a loop** for a deadline that belongs to something longer-lived than one
  iteration: it resets every time round.
- **Ignoring `ok`** from a receive: a closed channel delivers zero values forever, and a
  loop processes empty entries at full speed.
- **Appending to a slice after sending it**: a data race with the receiver.

## Check yourself

1. What does an unbuffered send guarantee to the sender that a buffered send doesn't?
2. Five worker goroutines send results on one channel. Who closes it, and how?
3. What happens on a send, a receive and a close for a nil channel? For a closed channel?
4. Why does setting a channel variable to nil inside a `for`-`select` loop work as an
   "off switch" for that case?
5. A batching loop uses `case <-time.After(maxWait):` and items arrive every 10ms with
   `maxWait` of 1s. When does a partial batch get flushed, and how do you fix it?
6. A handler waits for a worker's result with a 2s timeout and returns early on timeout.
   The worker sends on an unbuffered channel. What leaks, and what are two fixes?

<details>
<summary>Answers</summary>

1. That the receiver has taken the value: send and receive complete together (and the
   receive happens before the send completes). A buffered send only means the value is in
   the buffer.
2. None of the workers. Each calls `wg.Done()` when finished (or is started with `wg.Go`),
   and one separate goroutine runs `wg.Wait()` then `close(results)`.
3. Nil: send and receive block forever, close panics. Closed: send panics, close panics,
   receive returns any buffered values and then the zero value with `ok == false`.
4. A receive (or send) on a nil channel blocks forever, and `select` only chooses cases that
   can proceed, so a nil case is never chosen. The other cases work as normal.
5. Never, while items keep arriving faster than every second: each loop iteration creates a
   fresh one-second timer. Only when the input closes, or goes quiet for a full second. Fix:
   start one `time.NewTimer` when the first item of a batch arrives, select on its channel
   (nil while the batch is empty), and stop it when the batch is sent.
6. The worker goroutine leaks, blocked forever on its send once the handler has gone. Fixes:
   make the result channel buffered with capacity 1 so the send always completes; and/or
   pass the worker a `done` channel (or context) and select on it in the send, so the work
   itself stops too.

</details>

## Further reading

- *Learning Go*, 2nd ed. (Jon Bodner): ch. 12 (goroutines, channels, `select`, closing,
  nil channels, the done-channel and timeout patterns).
- *Concurrency in Go* (Katherine Cox-Buday): ch. 2 (CSP, and when to use channels or
  locks) and ch. 3 (goroutines and fork-join, channels and their ownership, `select`).
- [The Go Memory Model](https://go.dev/ref/mem): the "Channel communication" section.
- Go blog: [Go Concurrency Patterns: Pipelines and cancellation](https://go.dev/blog/pipelines),
  [Share Memory By Communicating](https://go.dev/blog/codelab-share).
- [The Go spec: Channel types, Send statements, Select statements](https://go.dev/ref/spec#Select_statements).
- Package docs: [time.NewTimer](https://pkg.go.dev/time#NewTimer) (the Go 1.23 timer changes),
  [sync.WaitGroup](https://pkg.go.dev/sync#WaitGroup), [runtime](https://pkg.go.dev/runtime)
  (`GOMAXPROCS`, `NumGoroutine`).
