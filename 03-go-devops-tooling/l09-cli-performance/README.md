# l09 CLI performance: benchmarks, profiles, allocations and many files at once

By the end you can write benchmarks with `testing.B` and `b.Loop`, compare runs with
`benchstat`, take CPU and memory profiles of a CLI (from a test and from a flag) and read
them with `go tool pprof`, find and remove allocations in a hot loop, use buffered I/O on
purpose, spread work over many files with a bounded pool of workers, and read an execution
trace to see where the time goes when the CPU isn't busy.

## Why it matters on a platform team

Platform tools chew through a lot of input: a day of access logs, every object in a bucket,
the manifests of every service in every cluster. A tool that takes 40 minutes gets run once a
day and nobody trusts its numbers; the same tool at 40 seconds becomes part of a CI gate or
an incident runbook. The fix is almost never "rewrite it in another language". It is: measure,
find the one or two things that dominate, change them, and prove the change with numbers.

## Concepts

### The loop: measure, change one thing, measure again

Performance work without numbers is guessing. The loop that works:

1. **Pin correctness first.** Tests (or a saved reference output) that tell you instantly if
   a change broke the result. Fast and wrong is worthless.
2. **Measure a baseline** on a realistic workload. Ten lines of input tell you nothing about
   ten million.
3. **Profile** to find where the time and the allocations actually go.
4. **Change one thing**, re-run the tests, re-measure, and compare with statistics, not by
   eyeballing two numbers.

Start with the coarse view. `time ./tool input/` prints three numbers: `real` (wall clock),
`user` (CPU time in your program, summed over all cores) and `sys` (CPU time in the kernel on
your behalf: reads, writes, opens). Reading them together is already a diagnosis:

| You see | It suggests |
|---|---|
| `user` ≈ `real`, one core busy | CPU-bound and single-threaded: parallelism could help |
| `user` much larger than `real` | already using several cores (or the garbage collector is) |
| `sys` large | many system calls: unbuffered reads or writes, tiny I/O |
| `real` much larger than `user + sys` | waiting: disk, network, locks, sleeping |

### Benchmarks with `testing.B`

A benchmark is a function in a `_test.go` file:

```go
func BenchmarkParse(b *testing.B) {
	data := loadFixture(b) // setup: runs once, not timed
	b.ReportAllocs()       // same as -benchmem, for this benchmark
	for b.Loop() {
		parse(data)
	}
}
```

`b.Loop` (Go 1.24+) is the modern form. The framework calls your function, `b.Loop` returns
`true` until it has enough samples, and only the time inside the loop counts, so you don't
need `b.ResetTimer()` after setup. It also keeps the loop body from being optimised away:
before `b.Loop`, a call whose result was unused could be removed by the compiler and you
would benchmark an empty loop. The older form, `for i := 0; i < b.N; i++`, still works; there
you call `b.ResetTimer()` after expensive setup yourself.

Running them:

```bash
go test -run '^$' -bench . -benchmem              # all benchmarks, no unit tests
go test -run '^$' -bench 'Parse' -count 10        # 10 repeats, for statistics
go test -run '^$' -bench . -benchtime 20x         # exactly 20 iterations each
```

- `-run '^$'` matches no test name, so unit tests don't run alongside.
- `-benchmem` adds `B/op` (bytes allocated per iteration) and `allocs/op` (heap
  allocations per iteration). Allocations are often a better signal than time: they are
  nearly deterministic, so a change shows up even on a noisy machine.
- `-benchtime` defaults to 1 s of looping per benchmark; `20x` fixes the iteration count,
  useful when one iteration is slow.
- Sub-benchmarks (`b.Run("size=1k", ...)`) let one benchmark sweep inputs or
  implementations. Naming them `key=value` makes them easy to compare later.

A result line reads `BenchmarkParse-16  354  3361581 ns/op  324386 B/op  12 allocs/op`: name,
`GOMAXPROCS` suffix, iterations run, then the averages per iteration.

### Comparing runs: `benchstat`

One run of each version proves nothing: laptops throttle, other processes wake up, caches
warm. `benchstat` (from `golang.org/x/perf`) reads repeated runs, reports the median with its
variation, and tells you whether a difference is statistically real:

```bash
go test -run '^$' -bench . -count 10 > old.txt
# ... make the change ...
go test -run '^$' -bench . -count 10 > new.txt
go run golang.org/x/perf/cmd/benchstat@latest old.txt new.txt
```

In the output, `± 3%` is the spread, `-44.07% (p=0.002 n=10)` is a real change, and `~` means
"no significant difference", which is the honest answer surprisingly often. Use at least 6
runs per side, ideally 10 or more. With sub-benchmarks named `impl=old` and `impl=new` you
can compare inside one file: `benchstat -col /impl results.txt`.

### CPU profiles

The CPU profiler interrupts the program about 100 times a second and records the call stack
that was running. After enough samples, the share of samples in a function is the share of
CPU time it used. Two ways to get one:

**From a test or benchmark:**

```bash
go test -run '^$' -bench Parse -cpuprofile cpu.out
go tool pprof -top -cum cpu.out
```

**From the real program, with a flag.** This profiles the actual workload, start to finish:

```go
if *cpuprofile != "" {
	f, err := os.Create(*cpuprofile)
	if err != nil {
		return err
	}
	defer f.Close()
	if err := pprof.StartCPUProfile(f); err != nil { // runtime/pprof
		return err
	}
	defer pprof.StopCPUProfile() // flushes the profile; must run before the process exits
}
```

`StopCPUProfile` must actually run. If your program ends with `os.Exit` from deep inside, the
deferred calls are skipped and you get an empty or truncated profile. This is one more reason
for the `main() { os.Exit(run(...)) }` shape from [l04](../l04-cli-tools/): defers in `run`
complete before `os.Exit`.

Long-running services usually expose the same profiles over HTTP with `net/http/pprof`
(`go tool pprof http://localhost:6060/debug/pprof/profile?seconds=30`). Keep that endpoint on
a private port: it reveals code structure and can be used to load the process.

Reading a profile in `go tool pprof`:

- `top` sorts by **flat** time: samples where the function itself was running.
- `top -cum` sorts by **cumulative** time: the function plus everything it called. Your own
  high-level functions show up here; in a benchmark profile the testing harness sits at the
  top, so read down to your code.
- `list parseLine` shows per-line samples inside a function: the expensive line, not just the
  expensive function.
- `go tool pprof -http=:8080 cpu.out` opens a browser UI with a call graph and a flame graph.

A pattern to recognise: lots of flat time in `runtime.mallocgc`, `runtime.memmove` or the GC
workers (`runtime.gcBgMarkWorker`, `runtime.scanobject`). The runtime isn't slow; your code is
allocating, and the profile is showing you the bill. Switch to the memory profile.

### Memory profiles and where allocations come from

```bash
go test -run '^$' -bench Parse -memprofile mem.out
go tool pprof -top -sample_index=alloc_space mem.out    # bytes allocated, all time
go tool pprof -top -sample_index=alloc_objects mem.out  # number of allocations
```

`alloc_*` counts everything allocated over the run (what costs CPU); `inuse_*` counts what
is still live when the profile was written (what costs RAM). For a program, write the profile
at the end: `pprof.Lookup("allocs").WriteTo(f, 0)`.

An allocation is a request for heap memory. It costs time to make, and the garbage collector
later spends CPU finding and freeing it. The compiler puts a value on the stack instead when it
can prove the value doesn't outlive the function (**escape analysis**);
`go build -gcflags=-m` prints those decisions (`... escapes to heap`).

Common sources in a hot loop, and the usual fix:

| Allocates per call | Usually instead |
|---|---|
| `strings.Split`, `strings.Fields` (a new slice each time) | walk the line with `bytes.Cut`, `bytes.IndexByte` or `strings.Cut` |
| `regexp` `Find*Submatch` (result slices) | hand-written parsing for a fixed format; or at least compile the regexp once, at package level |
| `string(b)` that you keep, `[]byte(s)` | keep working on `[]byte`; convert only what you store |
| `fmt.Sprintf` to build keys or numbers | `strconv.AppendInt` into a reused buffer; a struct key |
| `append` growing from empty, again and again | `make([]T, 0, n)` when you know `n`; reuse slices with `s = s[:0]` |
| `os.ReadFile` of a large file | stream it with `bufio.Scanner` or `bufio.Reader` |

One compiler detail is worth knowing because it surprises people: a map **lookup** written as
`m[string(b)]` does not allocate, because the compiler uses the bytes directly. A map
**assignment** with that key, including `m[string(b)]++`, has to store a real string, so it
allocates on every call. Look up first and store only when the key is new: for example
`map[string]*int`, or a map from the key to an index into a slice of counters.

`sync.Pool` can recycle large temporary buffers between goroutines, but reach for it last: it
adds complexity, and a buffer owned by one worker for its whole life is simpler and just as
fast.

### Buffered I/O

Every `Write` on an `*os.File` (including `os.Stdout`) is a system call. Writing a million
short lines one at a time is a million trips into the kernel, and shows up as a large `sys`
time. Wrap the writer and flush once:

```go
w := bufio.NewWriter(stdout) // 4 KiB buffer by default; NewWriterSize for more
defer w.Flush()              // forget this and the last few KiB never appear
```

Reading is the mirror image. `bufio.Scanner` reads big chunks and hands you one line at a
time; `sc.Bytes()` returns a slice into its buffer with no allocation, valid only until the
next `Scan`. Two details: a line longer than the scanner's buffer (64 KiB by default) stops
the scan with `bufio.ErrTooLong` unless you raise the limit with `sc.Buffer(buf, max)`, and
you must check `sc.Err()` after the loop or a read error looks like the end of the file.
`os.ReadFile` is fine for small files; for large inputs it costs memory equal to the file and
a delay before the first byte is processed.

### Many files: a bounded worker pool

When the input is many independent files, work on several at once. The shape that holds up:

```go
jobs := make(chan string)
parts := make([]*partial, workers) // one private result per worker
var wg sync.WaitGroup
for i := range workers {
	parts[i] = newPartial()
	wg.Add(1)
	go func() {
		defer wg.Done()
		for name := range jobs { // ends when jobs is closed
			parts[i].addFile(name) // no shared state: nothing to lock
		}
	}()
}
for _, f := range files {
	jobs <- f
}
close(jobs)
wg.Wait()
total := merge(parts) // single goroutine, after all workers are done
```

The decisions that matter:

- **How many workers.** For CPU-bound work, about one per core: `runtime.GOMAXPROCS(0)`.
  Since Go 1.25 that number respects a container's CPU limit on Linux, so a pod limited to 2
  CPUs on a 64-core node gets 2, not 64. `runtime.NumCPU()` still reports the whole machine.
  For I/O-bound work against an API, the limit is the API's quota, not your cores.
- **Bounded, not one goroutine per file.** Ten thousand goroutines all wanting CPU just queue
  in the scheduler and each holds its buffers in memory. A fixed pool caps both.
- **Private partial results, merged at the end.** Workers never touch shared maps, so there is
  no mutex in the hot path and no data race. The merge is short and single-threaded.
- **Deterministic output.** Files finish in a different order on every run. Sums and counts
  don't care; anything order-sensitive does. Sort the final output, and make sure the result
  doesn't depend on which worker saw which file.
- **Errors without leaks.** If a worker fails, the others must still finish or be told to
  stop, and nobody may block forever on a channel send. Record the error and keep draining
  `jobs`, or use `errgroup` with a context ([l05](../l05-automating-commands/)) so the
  first error cancels the rest.
- **The serial part limits the gain** (Amdahl's law). If 20% of the run is single-threaded
  (walking the tree, the final merge and sort, printing), no number of workers takes the total
  below that 20%. Profile again after adding workers: the serial part is now the hot spot.

Always run the tests with `-race` after adding goroutines. The race detector instruments
memory accesses and reports two goroutines touching the same memory without synchronisation;
a program built with `go build -race` exits with status 66 when it finds one.

### Execution traces

A CPU profile only sees code that is running. It cannot show a core sitting idle, a goroutine
waiting for a lock, or a GC pause stopping everything. The **execution tracer** records events
over time: every goroutine start, block and unblock, each processor's timeline, system calls
and GC phases.

```bash
go test -run '^$' -bench Parse -benchtime 20x -trace trace.out
go tool trace trace.out        # starts a local web server and opens a browser
```

For a program, call `trace.Start(f)` and `trace.Stop()` from `runtime/trace`, the same way as
the CPU profile flag. In the viewer, look for gaps in the per-processor rows (idle cores: not
enough parallel work, or one goroutine doing everything), and in the goroutine analysis for
time spent "runnable" (waiting for a core: too many goroutines) or "blocked" (waiting on a
channel, a lock or I/O). Since Go 1.25, `trace.FlightRecorder` keeps the last few seconds of
trace in memory so a long-running program can save a trace right after something goes wrong.

### Profile-guided optimisation, briefly

Put a representative CPU profile at `default.pgo` in the main package's directory and
`go build` uses it to inline and optimise the hot paths more aggressively. The gain is
typically a few percent. It is the last step, not the first: fixing an algorithm or removing
allocations is usually worth far more.

## Try it

Two ways to count requests per status code, benchmarked, compared, profiled and traced.

```bash
mkdir -p /tmp/perftry && cd /tmp/perftry && go mod init example.com/perftry
cat > count.go <<'EOF'
package perftry

import (
	"bufio"
	"bytes"
	"io"
	"strings"
)

// CountSplit counts requests per status code the obvious way.
func CountSplit(data string) map[string]int {
	counts := map[string]int{}
	for _, line := range strings.Split(data, "\n") {
		f := strings.Fields(line)
		if len(f) == 3 {
			counts[f[1]]++
		}
	}
	return counts
}

// CountScan does the same work as a stream, without a slice per line.
func CountScan(r io.Reader) map[string]int {
	counts := map[string]int{}
	sc := bufio.NewScanner(r)
	for sc.Scan() {
		f1, rest, ok := bytes.Cut(sc.Bytes(), []byte(" "))
		if !ok || len(f1) == 0 {
			continue
		}
		status, f3, ok := bytes.Cut(rest, []byte(" "))
		if !ok || len(status) == 0 || len(f3) == 0 || bytes.IndexByte(f3, ' ') >= 0 {
			continue
		}
		counts[string(status)]++
	}
	return counts
}
EOF
cat > count_test.go <<'EOF'
package perftry

import (
	"fmt"
	"maps"
	"strings"
	"testing"
)

func input(n int) string {
	var sb strings.Builder
	codes := []string{"200", "200", "200", "404", "500"}
	for i := range n {
		fmt.Fprintf(&sb, "/api/%d %s %dms\n", i%50, codes[i%len(codes)], i%300)
	}
	return sb.String()
}

func TestSame(t *testing.T) {
	in := input(1000)
	want := CountSplit(in)
	if got := CountScan(strings.NewReader(in)); !maps.Equal(got, want) {
		t.Errorf("scan %v, want %v", got, want)
	}
}

func BenchmarkCount(b *testing.B) {
	in := input(100_000) // setup before the loop is not timed
	b.Run("impl=split", func(b *testing.B) {
		for b.Loop() {
			CountSplit(in)
		}
	})
	b.Run("impl=scan", func(b *testing.B) {
		for b.Loop() {
			CountScan(strings.NewReader(in))
		}
	})
}
EOF
go test . && go test -run '^$' -bench . -benchmem
```

You should see something like this (numbers vary by machine):

```
BenchmarkCount/impl=split-16   206   5902185 ns/op   6405949 B/op   100003 allocs/op
BenchmarkCount/impl=scan-16    354   3361581 ns/op    324386 B/op   100004 allocs/op
```

The streaming version is faster and allocates far fewer bytes, but look at `allocs/op`: still
one allocation per line. Profile it to find out why:

```bash
go test -run '^$' -bench 'Count/impl=scan' -memprofile mem.out
go tool pprof -list CountScan -sample_index=alloc_objects mem.out
```

The allocations sit on the `counts[string(status)]++` line: an assignment with a converted
key. Now fix it. Add a `CountScanPtr` that keeps a `map[string]*int`, increments through the
pointer when the key exists, stores a new key only the first time, and converts to
`map[string]int` at the end. Add it to `TestSame` and as a third sub-benchmark,
`impl=scanptr`. Then compare all three with statistics:

```bash
go test -run '^$' -bench . -benchmem -count 6 > results.txt
go run golang.org/x/perf/cmd/benchstat@latest -col /impl results.txt
```

(The `go run ...@latest` line downloads benchstat the first time; it needs network access.)
Expect `allocs/op` for `scanptr` to drop to a handful, independent of the number of lines, and
a further drop in `sec/op`.

Then look at the CPU side of the slow version, and at a trace:

```bash
go test -run '^$' -bench 'Count/impl=split' -cpuprofile cpu.out
go tool pprof -top -cum cpu.out | head -15     # CountSplit, then strings.Fields, then the GC
go tool pprof -top cpu.out | head -15          # flat: where the CPU actually was
go test -run '^$' -bench 'Count/impl=split' -benchtime 50x -trace trace.out
go tool trace trace.out                        # Ctrl-C to stop the viewer's server
```

In the flat view, notice how much of the time is in the runtime (allocation and GC
functions) rather than in your code. In the trace, find the GC rows and see how often the
collector runs during the `split` benchmark.

`rm -rf /tmp/perftry` when done.

## Common mistakes

- **Optimising without a profile.** The slow part is rarely where you guessed. Profile first.
- **Benchmarking setup.** Expensive setup inside the timed loop, or (with the old `b.N` form)
  no `b.ResetTimer()` after it. The numbers measure your fixture, not your code.
- **Comparing single runs.** A 5% "improvement" from one run each is noise. Use `-count 10`
  and `benchstat`; trust `~`.
- **Tiny inputs.** A benchmark over 10 lines hides every per-file and per-line cost that a
  10-million-line production run pays.
- **Empty CPU profile.** `os.Exit` or `log.Fatal` ran before `pprof.StopCPUProfile`. The file
  exists but `pprof` reports no samples or fails to parse it.
- **`bufio.Writer` without `Flush`.** The last lines of output silently vanish.
- **`sc.Bytes()` kept past the next `Scan`.** The bytes are overwritten; stored "copies"
  change under you. Convert to `string` (one allocation) only for what you keep.
- **Unbounded goroutines.** One per file works on the test directory and falls over (memory,
  open file limits: `too many open files`) on the real one.
- **Shared map written by several workers.** `fatal error: concurrent map writes`, or, with
  `-race`, `WARNING: DATA RACE`. Give each worker its own and merge.
- **Output that depends on completion order.** Passes on your laptop, differs in CI. Sort.
- **`runtime.NumCPU()` for pool size in a container** on Go versions before 1.25: dozens of
  CPU-bound workers throttled by a 2-CPU limit, slower than 2 workers.

## Check yourself

1. What does `b.Loop` do that `for i := 0; i < b.N; i++` doesn't?
2. `benchstat` prints `~` for your change. What does that mean, and what should you do?
3. In `pprof`, what is the difference between flat and cumulative time, and which do you sort
   by to find your own slow function?
4. A CPU profile shows 40% of samples in `runtime.mallocgc` and the GC. What does that tell
   you, and what do you look at next?
5. Why does `m[string(b)]` not allocate when `m[string(b)]++` does?
6. You add 16 workers and the tool gets only 2x faster on a 16-core machine. Name two likely
   reasons and the tool that would show each.

<details>
<summary>Answers</summary>

1. It times only the loop, so setup before it isn't counted without `ResetTimer`, and it keeps
   the body's calls from being optimised away as dead code. It also decides the iteration
   count itself.
2. No statistically significant difference between the two sets of runs: either the change
   doesn't matter, or the noise hides it. Run more repeats (`-count`), reduce noise (close
   other programs, plug in the laptop), or accept that the change didn't help.
3. Flat is time in the function's own code; cumulative includes everything it calls. Sort by
   cumulative (`top -cum`) to find your high-level function, then `list` it to see which line
   is expensive.
4. The program is allocating heavily and the allocator and collector are using the CPU. Take a
   memory profile with `-sample_index=alloc_objects` or `alloc_space` and find the
   allocating lines.
5. A lookup only needs to compare bytes, and the compiler can use the slice directly. An
   assignment stores the key in the map, so it needs a real, immutable string, which means
   copying the bytes into a new allocation.
6. A large serial part (walking the tree, merging, sorting, printing) that no number of workers
   speeds up: the CPU profile after the change shows it as the new hot spot. Or workers
   waiting (lock contention, a single channel bottleneck, disk I/O, GC pauses) rather than
   computing: the execution trace shows idle processors and blocked or runnable goroutines.

</details>

## Further reading

- *Powerful Command-Line Applications in Go* (Ricardo Gerardi): ch. 5, "Improving the
  Performance of Your CLI Tools" (benchmarks, profiling, tracing and a worker pool on a CSV
  tool).
- Go docs: [Diagnostics](https://go.dev/doc/diagnostics) (profiling, tracing, debugging),
  [A Guide to the Go Garbage Collector](https://go.dev/doc/gc-guide),
  [Profile-guided optimization](https://go.dev/doc/pgo),
  [Data race detector](https://go.dev/doc/articles/race_detector).
- Go blog: [Profiling Go programs](https://go.dev/blog/pprof),
  [More predictable benchmarking with testing.B.Loop](https://go.dev/blog/testing-b-loop),
  [Container-aware GOMAXPROCS](https://go.dev/blog/container-aware-gomaxprocs),
  [More powerful Go execution traces](https://go.dev/blog/execution-traces-2024),
  [Flight Recorder in Go 1.25](https://go.dev/blog/flight-recorder).
- Package docs: [testing](https://pkg.go.dev/testing) (`B.Loop`, `B.ReportAllocs`),
  [runtime/pprof](https://pkg.go.dev/runtime/pprof), [runtime/trace](https://pkg.go.dev/runtime/trace),
  [net/http/pprof](https://pkg.go.dev/net/http/pprof), [bufio](https://pkg.go.dev/bufio),
  [benchstat](https://pkg.go.dev/golang.org/x/perf/cmd/benchstat).
