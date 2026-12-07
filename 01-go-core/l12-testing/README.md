# l12 Testing: tables, fakes, httptest, race, coverage, fuzzing, benchmarks

By the end you can write table-driven tests with subtests, use the `testing` helpers that keep
tests clean (`t.Helper`, `t.Cleanup`, `t.TempDir`, `t.Parallel`), test code that talks HTTP
without the network, replace dependencies with fakes through interfaces, keep golden files and
test data in `testdata/`, and use the race detector, coverage, fuzzing and benchmarks, and
you can tell a suite that *runs* code from one that would *catch a bug* in it.

## Why it matters on a platform team

Platform code fails in expensive ways: a rollout controller that promotes a bad canary, a
cleanup job that deletes the wrong namespace, a config renderer that drops a field. Tests are
how you change that code next year without fear. Go's testing tools are built in, so the
habits are the same in every Go repo you'll open, including Kubernetes, Terraform providers
and Prometheus.

## Concepts

### The basics

Tests live in `_test.go` files next to the code. A test is `func TestXxx(t *testing.T)`.
`go test ./...` builds a test binary per package and runs it.

- `t.Errorf` records a failure and **continues**; `t.Fatalf` records it and stops this test.
  Prefer `Errorf` so one run shows every broken case; use `Fatalf` when continuing makes no
  sense (setup failed, a nil result you're about to dereference).
- `package foo` tests can reach unexported names; `package foo_test` tests see only the
  exported API, like a real caller. Both can live in the same directory.
- Failure messages state the input, what you got and what you wanted:
  `ParseLabels("a=1,") = map[a:1], nil; want an error`.

### Table-driven tests and subtests

One test function, a slice of cases, a loop, and `t.Run` for each case:

```go
func TestParseLabels(t *testing.T) {
	tests := []struct {
		name    string
		in      string
		want    map[string]string
		wantErr bool
	}{
		{name: "single", in: "team=payments", want: map[string]string{"team": "payments"}},
		{name: "two", in: "team=payments,tier=1", want: map[string]string{"team": "payments", "tier": "1"}},
		{name: "empty value", in: "team=", wantErr: true},
		{name: "trailing comma", in: "team=payments,", wantErr: true},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := ParseLabels(tt.in)
			if (err != nil) != tt.wantErr {
				t.Fatalf("ParseLabels(%q) error = %v, wantErr %v", tt.in, err, tt.wantErr)
			}
			if !maps.Equal(got, tt.want) {
				t.Errorf("ParseLabels(%q) = %v, want %v", tt.in, got, tt.want)
			}
		})
	}
}
```

Each subtest has a name (`TestParseLabels/trailing_comma`), passes or fails on its own, and
can be run alone: `go test -run 'TestParseLabels/trailing' -v ./...`. Adding a case is one
line, which is why people actually add them.

### Helpers that keep tests honest

- **`t.Helper()`** at the top of a helper function makes failures point at the line that
  *called* the helper, not at the helper's own `t.Fatalf`.
- **`t.Cleanup(fn)`** registers cleanup that runs when the test (and its subtests) finish,
  even after `Fatal`. Better than `defer` in helpers, because the helper returns before the
  test ends.
- **`t.TempDir()`** gives a fresh directory, removed automatically.
- **`t.Setenv("K", "v")`** sets an environment variable for this test and restores it after.
- **`t.Context()`** (Go 1.24+) is a context canceled just before cleanup runs.

```go
func startFakeRegistry(t *testing.T, images map[string]string) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(registryHandler(images))
	t.Cleanup(srv.Close)
	return srv
}
```

### `t.Parallel`

`t.Parallel()` lets a test (or subtest) run at the same time as other parallel tests in the
package. It speeds up slow suites and flushes out shared state. The rules: parallel tests
must not touch shared mutable state (package variables, the working directory, the same
files), and `t.Setenv` and `t.Chdir` panic in a parallel test. Since Go 1.22 each loop
iteration has its own `tt` variable, so the old `tt := tt` line is unnecessary (if the
module's `go` line is 1.22 or later).

### Fakes through interfaces

Code that calls a database, a cloud API or a cluster is hard to test unless it depends on an
**interface** you can replace:

```go
type NodeLister interface {
	ListNodes(ctx context.Context) ([]Node, error)
}

func CordonCandidates(ctx context.Context, nl NodeLister, maxAge time.Duration) ([]string, error)
```

In tests, a few lines of struct replace the real thing:

```go
type fakeLister struct {
	nodes []Node
	err   error
	calls int
}

func (f *fakeLister) ListNodes(ctx context.Context) ([]Node, error) {
	f.calls++
	return f.nodes, f.err
}
```

A fake returns canned answers and records what it was asked, so a test can also check *how*
it was called (which names, how many times). Keep the interface small: define it in the
package that uses it, with only the methods that package needs. Hand-written fakes are
usually clearer than generated mocks; reach for a mock library only when the interface is
large and stable.

### `net/http/httptest`

Two tools, one for each side of HTTP:

```go
// Testing a client: a real server on 127.0.0.1 with a random port.
srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
	if got := r.URL.Query().Get("ns"); got != "payments" {
		t.Errorf("ns = %q", got)
	}
	w.Header().Set("Content-Type", "application/json")
	fmt.Fprint(w, `{"pods": 3}`)
}))
defer srv.Close()
client := NewClient(srv.URL)            // point your code at srv.URL

// Testing a handler: no network at all.
rec := httptest.NewRecorder()
req := httptest.NewRequest(http.MethodGet, "/healthz", nil)
healthHandler(rec, req)
if rec.Code != http.StatusOK { ... }
```

The server sees exactly what your code sent (path, query, headers, body), and can answer with
any status, a broken body, or a delay, which is how you test the failure paths that are hard
to trigger against a real service. Errors in a handler should use `t.Errorf`, not
`t.Fatalf`: `Fatal` must be called from the goroutine running the test, and handlers run on
the server's goroutines.

### `testdata/` and golden files

The `go` tool ignores directories named `testdata`, and tests run with the package directory
as the working directory, so `os.ReadFile("testdata/input.yaml")` just works. Put fixture
files there.

A **golden file** holds the expected output of a test (a rendered manifest, a CLI's output).
The test compares against it, and a flag regenerates it when the change is intended:

```go
var update = flag.Bool("update", false, "rewrite golden files")

func TestRender(t *testing.T) {
	got := Render(loadFixture(t, "testdata/app.yaml"))
	golden := filepath.Join("testdata", "app.golden")
	if *update {
		if err := os.WriteFile(golden, got, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	want, err := os.ReadFile(golden)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, want) {
		t.Errorf("Render output differs from %s; run go test -update and review the diff", golden)
	}
}
```

`go test -run TestRender -update` regenerates; `git diff` is the review.

### The race detector

`go test -race ./...` instruments memory accesses and reports two goroutines touching the same
variable without synchronization, with both stack traces. It finds only races that **happen
during the run**, so it is only as good as the tests that exercise concurrent paths. It slows
tests down (often 2-10x) and needs cgo; run it in CI on every change anyway. Concurrency
itself is module 02.

### Coverage

```bash
go test -cover ./...                         # a percentage per package
go test -coverprofile=cover.out ./...
go tool cover -func=cover.out                # per function
go tool cover -html=cover.out                # source, coloured by covered or not
```

Coverage tells you which lines **ran**. It says nothing about whether a test would notice if
a line were wrong. A test that calls `Decide` and never checks the result covers every line
and catches nothing. Use coverage to find untested code, not as proof of quality.

### Mutation testing: would the tests catch a bug?

**Mutation testing** asks the question coverage can't: change the code a little (`>` to
`>=`, drop a condition, swap two arguments) and see whether any test fails. A change no test
notices is a **surviving mutant**, a bug your suite would let through. Tools exist for Go,
but the idea matters more than the tool: when you write a test, ask which wrong
implementation it would reject. Boundaries (`>` vs `>=`), each side of an `||`, the error
path, and the argument order of calls to dependencies are where mutants survive.

### Fuzzing

A fuzz test runs your code with generated inputs, looking for panics or broken invariants:

```go
func FuzzParseLabels(f *testing.F) {
	f.Add("team=payments,tier=1")             // seed corpus
	f.Add("")
	f.Fuzz(func(t *testing.T, s string) {
		labels, err := ParseLabels(s)
		if err != nil {
			return
		}
		again, err := ParseLabels(FormatLabels(labels))   // round trip must hold
		if err != nil || !maps.Equal(labels, again) {
			t.Errorf("round trip of %q failed: %v, %v", s, again, err)
		}
	})
}
```

`go test` runs only the seeds. `go test -fuzz=FuzzParseLabels -fuzztime=30s` generates new
inputs; a failing input is saved under `testdata/fuzz/FuzzParseLabels/` and becomes a
permanent regression test. Fuzz anything that parses untrusted or user-written input.

### Benchmarks

```go
func BenchmarkParseLabels(b *testing.B) {
	for b.Loop() {                              // Go 1.24+; older code uses for i := 0; i < b.N; i++
		ParseLabels("team=payments,tier=1,region=eu")
	}
}
```

`go test -bench=ParseLabels -benchmem ./...` prints time and allocations per operation.
Compare before and after a change with several runs (`-count=10`) and the `benchstat` tool;
a single run is noise.

### Slow and integration tests

Tests that need a real cluster, a database or a cloud account should not run on every
`go test ./...`. Two common gates:

```go
//go:build integration                         // only with: go test -tags integration ./...
```

```go
if testing.Short() {
	t.Skip("needs a running k3d cluster")      // skipped with: go test -short ./...
}
```

Build tags keep the code out of normal builds entirely; `-short` is a runtime switch. Many
teams run `-short` locally and the tagged suite in a CI stage with real infrastructure.

### `TestMain`

`func TestMain(m *testing.M)` runs instead of the tests, for setup that is shared by the whole
package (start one container, build one binary). Call `m.Run()` and return or exit with its
result (`os.Exit(m.Run())`); if you drop the result, failing tests can look like a pass.
Most packages don't need it.

## Try it

```bash
mkdir -p /tmp/testtry && cd /tmp/testtry && go mod init example.com/testtry
cat > labels.go <<'EOF'
package testtry

import (
	"fmt"
	"strings"
)

// ParseLabels parses "k=v,k2=v2". Keys and values must be non-empty.
func ParseLabels(s string) (map[string]string, error) {
	out := map[string]string{}
	for _, pair := range strings.Split(s, ",") {
		k, v, ok := strings.Cut(pair, "=")
		if !ok || k == "" || v == "" {
			return nil, fmt.Errorf("bad label %q in %q", pair, s)
		}
		out[k] = v
	}
	return out, nil
}
EOF
```

1. Write `labels_test.go` with the table test from this lesson (add `import ("maps";
   "testing")`). Run `go test -v ./...` and `go test -cover ./...`.
2. **Mutate by hand.** Change `v == ""` to `false` (accept empty values). Do your tests fail?
   Put it back, then delete `k == "" ||` and ask the same question. Add the cases that were
   missing.
3. What should `ParseLabels("")` return? Decide, write the case, and fix the code to match.
4. Add the fuzz test (write a `FormatLabels` first, with sorted keys) and run
   `go test -fuzz=FuzzParseLabels -fuzztime=20s`. If it finds something, look in
   `testdata/fuzz/`.
5. Add the benchmark and run `go test -bench=. -benchmem`.

`rm -rf /tmp/testtry` when done.

## Common mistakes

- **Tests that assert nothing**, or only that `err == nil`. Full coverage, zero protection.
- **Only happy paths.** The bugs live in boundaries and error paths.
- **`Fatal` from a goroutine** (an HTTP handler, a worker): not allowed; use `Errorf`.
- **Comparing error strings** instead of `errors.Is`/`As`: breaks when wording changes.
- **Shared state between parallel tests**: flaky failures that disappear under `-run`.
- **Trusting `(cached)`** when the test depends on files or the environment: use `-count=1`.
- **Real network calls in unit tests**: slow and flaky. Use `httptest` and fakes.
- **A benchmark whose result is never used**: the compiler may remove the work. `b.Loop`
  protects against that; with `b.N` loops, assign the result to a package-level variable.
- **`TestMain` that doesn't return the result of `m.Run()`**.

## Check yourself

1. When do you use `t.Errorf` and when `t.Fatalf`?
2. What does `t.Helper()` change, and when does it matter?
3. Your suite has 100% coverage of a function, but a bug in it shipped anyway. How is that
   possible, and what technique would have found the gap?
4. How do you test code that calls a metrics service over HTTP without the real service?
   Name two approaches and when each fits.
5. `go test -race` reports nothing. Does that mean the code has no data races?
6. How do you keep a test that needs a real cluster out of `go test ./...` on a laptop?

<details>
<summary>Answers</summary>

1. `Errorf` when the test can usefully continue (other cases, other fields to check);
   `Fatalf` when it can't (setup failed, a nil value would panic next).
2. Failures inside the helper are reported at the caller's line, so you see which test case
   failed rather than the helper's internals. It matters for any shared assertion or setup
   function.
3. Coverage only shows the lines ran. If no assertion checks the behaviour that was wrong (a
   boundary, one side of an `||`, an argument order), the bug passes. Mutation testing finds
   these: change the code slightly and check that some test fails.
4. Put the HTTP calls behind an interface and pass a fake in unit tests of the logic; and
   test the HTTP client code itself against `httptest.NewServer`, which lets you check the
   request it sends and return any status or body. Usually both, at different layers.
5. No. It reports only races that happened during that run, so it depends on tests that
   actually exercise the concurrent paths.
6. A `//go:build integration` tag on the file (run with `-tags integration`), or
   `if testing.Short() { t.Skip(...) }` (skipped with `-short`).

</details>

## Further reading

- *Learning Go*, 2nd ed. (Jon Bodner): ch. 15 (writing tests).
- Package docs: [testing](https://pkg.go.dev/testing),
  [net/http/httptest](https://pkg.go.dev/net/http/httptest),
  [`go help testflag`](https://pkg.go.dev/cmd/go#hdr-Testing_flags).
- [Go Fuzzing](https://go.dev/doc/security/fuzz/), [Data Race Detector](https://go.dev/doc/articles/race_detector),
  Go blog: [The cover story](https://go.dev/blog/cover),
  [More predictable benchmarking with testing.B.Loop](https://go.dev/blog/testing-b-loop).
- Go wiki: [TableDrivenTests](https://go.dev/wiki/TableDrivenTests).
