# l09 challenge: make `logagg` fast without changing a byte of its output

**Type:** build to a contract (performance). **Time:** 2-3 hours.

`logagg` summarises access logs: requests, 5xx errors, bytes and latency percentiles per
path. The on-call runbook says to run it over a day of logs during an incident. It is correct,
and it takes long enough that people skip that step. You're asked to make it at least **5x
faster** and to stop it allocating on every line, **without changing its output in any way**:
dashboards and alert scripts parse it. Standard library only.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored) and writes ~200 MB of logs to work/corpus/
cd work
go build -o logagg . && time ./logagg corpus > before.txt
```

`work/` is a module, `example.com/logagg`, whose `main.go` is the slow version. The corpus is
generated (deterministically, by `gen/`) and holds 160 log files in per-host directories,
some decoy files that must be skipped, and an `edge/` directory of awkward cases. Keep
`before.txt`: your output must match it exactly. `./teardown.sh` deletes the corpus and any
profiles when you're done.

## Contract

### Command line

```
logagg [-workers N] [-cpuprofile FILE] [-memprofile FILE] PATH...
```

- Each `PATH` that is a directory is walked recursively; the files read are the **regular
  files whose name ends in `.log`** (symlinks are not followed or read). Any other `PATH` is
  read as a file whatever its name. A file named twice is read twice.
- `-workers N`: how many files may be processed at the same time. Default
  `runtime.GOMAXPROCS(0)`. **The output must be the same for every `N`.**
- `-cpuprofile FILE`: write a CPU profile of the whole run to `FILE`.
- `-memprofile FILE`: write an allocation profile (`pprof.Lookup("allocs")`) to `FILE` at the
  end of the run.
- `main` stays a wrapper around `func run(args []string, stdout, stderr io.Writer) int` in
  package `main` at the root of `work/`. A hidden benchmark calls it.

### Input lines

Lines end with `\n`; the last line of a file may have no `\n`. An empty line is skipped and
not counted. Every other line is counted in `LINES` and is either **valid** or **malformed**.
A valid line has exactly 8 fields separated by single spaces, with no empty field:

```
2026-11-03T14:22:07.123Z web-07 req=9f1c2a7b3e4d5f60 GET /api/v1/orders?page=3 200 5123 37ms
timestamp                host   request-id           method target           status bytes duration
```

| Field | Rule |
|---|---|
| 1-4 | any non-empty text without spaces (not otherwise checked) |
| 5, target | starts with `/`. The **path** is the target up to (not including) the first `?` |
| 6, status | 3 digits, the first one `1`-`5` |
| 7, bytes | 1 to 12 digits |
| 8, duration | 1 to 9 digits followed by `ms` (milliseconds) |

Leading zeros are allowed (`007ms` is 7). Anything else is malformed: counted in `MALFORMED`
and otherwise ignored. The input contains no tabs or carriage returns. The starter's regular
expression is an exact statement of these rules.

### Output

On success, stdout is exactly what the starter prints for the same arguments: a header, one
line per path (sorted by path, byte order), a `TOTAL` line over all valid lines, and a
summary line. Fields are separated by one space:

```
PATH REQUESTS ERRORS BYTES P50 P95 P99 MAX
/api/v1/items 222608 4363 55675737685 2083 13256 19343 29032
...
TOTAL 2310782 46287 1577515694781 2069 13260 19413 999999999
FILES 166 LINES 2320022 MALFORMED 9240
```

`ERRORS` counts statuses 500-599. `P50`/`P95`/`P99` are **nearest-rank** percentiles of the
durations: sort them, and take the value at rank `ceil(p × n / 100)`, counting from 1. `MAX` is
the largest duration. With no valid lines, the `TOTAL` percentiles and `MAX` are `0`.

### Errors

| Exit | When | stdout |
|---|---|---|
| `0` | success | the report |
| `1` | a path doesn't exist, or a file or directory can't be read | empty |
| `2` | usage: no paths, `-workers` below 1, an unknown flag | empty |

Messages go to stderr. A failure must not leave goroutines blocked forever.

### Performance

- **Speed:** at least **5x faster** than the starter on a ~200 MB corpus. `verify.sh` builds
  the original `starter/` and your `work/` and times them on the same machine in the same run,
  interleaved, median of 5 runs each. It's a ratio, so the speed of your machine doesn't
  matter.
- **Allocations:** a hidden benchmark calls `run` on a 200,000-line corpus with
  `b.ReportAllocs()`. **At most 20,000 allocs/op** (0.1 per line): no allocation per line.
- **Race-free:** a `-race` build is run with `-workers 8` and must find nothing.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (about 30 seconds to a couple of minutes)
```

`verify.sh` runs gofmt, `go vet`, checks you have at least one benchmark, runs your tests with
`-race`, generates **new** corpora with different seeds, compares your output byte for byte
with the starter's on them (with several `-workers` values, named files, the edge cases and
the error cases), runs the race build, reads your two profiles with `go tool pprof`, and then
measures the speed ratio and the allocations.

## Rules

- No AI assistance. `go doc testing.B.Loop`, `go doc runtime/pprof`, `go doc bufio.Scanner`,
  `go tool pprof -help` and the tutorial are your references.
- **Profile before every change, and keep the evidence.** Before your first edit, take a CPU
  profile and an allocation profile of the starter on the corpus and write its top three
  functions in `MY-NOTES.md`. After each change, re-measure and record the numbers.
- Write at least one benchmark in a `_test.go` file and compare versions with `benchstat`
  (`-count` of 6 or more).
- Don't edit `verify.sh`, `starter/` or `gen/`.
- Solutions are in a separate repository. Open one only after `verify.sh` passes, or after
  fifteen minutes stalled with your notes written.
