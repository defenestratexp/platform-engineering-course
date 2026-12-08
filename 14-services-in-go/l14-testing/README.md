# l14 Testing a Go web service at every level

By the end you can test a Go service from the smallest pure function up to real SQL against
a real database: table-driven unit tests with sub-tests, handler and middleware tests with
`httptest`, end-to-end tests through the full router with cookies and redirects, fakes behind
interfaces so handlers test without a database, and integration tests that build their own
tables and are skipped unless you ask for them.

## Why it matters on a platform team

Platform code is depended on by everyone, so it's the code most worth testing and the code
interviewers probe hardest: "how would you test this handler without a database?", "what's
the difference between a data race and a race condition?", "how do you keep slow tests out of
the fast loop?". A suite with clear layers also makes CI (l17) cheap: unit and handler tests
on every push in seconds, integration tests where a database exists.

## Concepts

### The test pyramid for a web service

| Layer | What it exercises | Needs | Speed |
|---|---|---|---|
| unit | pure functions: formatters, validators | nothing | microseconds |
| handler / middleware | one `http.Handler` in isolation | `httptest.NewRecorder` | microseconds |
| end-to-end | the real router + middleware + handlers + templates | `httptest.NewServer`, fakes for storage | milliseconds |
| integration | real SQL against a real database | a test database | tens of milliseconds and up |

Most tests belong at the bottom. The higher layers catch wiring mistakes (middleware in the
wrong order, a route that isn't registered) that no unit test can.

### Table-driven tests and sub-tests

One test function, a slice of cases, and `t.Run` per case:

```go
func TestSlug(t *testing.T) {
	cases := []struct {
		name, in, want string
	}{
		{"lower-cases", "Hello", "hello"},
		{"spaces become dashes", "a b  c", "a-b-c"},
		{"empty stays empty", "", ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := slug(c.in); got != c.want {
				t.Errorf("slug(%q) = %q, want %q", c.in, got, c.want)
			}
		})
	}
}
```

Each sub-test reports its own name (`TestSlug/empty_stays_empty`), can be run alone with
`go test -run 'TestSlug/empty'`, and a failure in one doesn't stop the others. Use
`t.Errorf` to record a failure and keep going, `t.Fatalf` when continuing makes no sense
(the setup failed). Mark helpers with `t.Helper()` so failures point at the caller's line.
`t.Cleanup(func(){...})` registers teardown that runs when the test (and its sub-tests)
finish, even after `t.Fatal`.

### One handler: `httptest.NewRecorder`

A `ResponseRecorder` is a `ResponseWriter` that remembers what was written:

```go
rr := httptest.NewRecorder()
req := httptest.NewRequest(http.MethodGet, "/health", nil)
healthHandler(rr, req)

if rr.Code != http.StatusOK { ... }
body := rr.Body.String()
hdr := rr.Header().Get("Content-Type")
```

Middleware tests the same way: wrap a trivial `next` handler and check both what the
middleware added and that `next` ran (or didn't).

### The whole stack: `httptest.NewServer` / `NewTLSServer`

To test routing, middleware order, sessions and templates together, start a real server on
a loopback port with your application's top-level handler, and talk to it with a real
client:

```go
srv := httptest.NewTLSServer(app.handler())   // whatever returns your router + middleware
defer srv.Close()

client := srv.Client()                          // trusts the test server's certificate
jar, _ := cookiejar.New(nil)
client.Jar = jar                                // keep session cookies between requests
client.CheckRedirect = func(*http.Request, []*http.Request) error {
	return http.ErrUseLastResponse              // report a 303, don't follow it
}
```

With a jar and no redirect-following, a test can do exactly what a browser does: GET a
form, pull the CSRF token out of the HTML, POST it back, and assert on the `303` and its
`Location`. The token is inside an HTML attribute, so `html/template` may have escaped
characters in it (`+` becomes `&#43;`); unescape with `html.UnescapeString` before sending
it back.

Wrap the server and client in a small test helper type with `get` and `post` methods, so
each test reads like a script of what the user does.

### Fakes: interfaces declared by the consumer

The handlers need "something that can find a note" and "something that can check a
password", not a `*sql.DB`. Declare exactly those methods as interfaces **in the package that
uses them** (`cmd/web`), store the interface in the application struct, and let `main` pass
the real models:

```go
// in cmd/web: what the handlers need
type noteFinder interface {
	Find(id int) (models.Note, error)
}
```

The real model satisfies it without knowing it exists (Go interfaces are satisfied
implicitly). A test passes a fake instead:

```go
type stubNotes struct{}

func (stubNotes) Find(id int) (models.Note, error) {
	if id == 7 {
		return models.Note{ID: 7, Title: "seven"}, nil
	}
	return models.Note{}, models.ErrMissing
}
```

Now the "not found", "server error" and "found" paths of a handler are each one line of
setup. When you add a method to the interface later, every fake stops compiling until you
implement it, which is the compiler reminding you to think about tests.

Sessions in tests: scs's default store is in-memory, so a test app built with `scs.New()`
and no MySQL store needs no database at all.

Logging in tests: give the app `slog.New(slog.DiscardHandler)` so passing tests stay quiet.

### Integration tests: real SQL, opt-in

Fakes prove the handlers; they say nothing about whether your SQL is right. Integration
tests run the models against a real, **separate** test database:

- **Separate database, separate account.** Tests create and drop tables, so the account
  needs DDL rights that the app's `web` account must never have. Different database means a
  test run can't destroy real data.
- **Fresh state every test.** Drop and create the tables at the start of each test, insert
  known rows, and drop them again in `t.Cleanup`. Dropping first as well means a run that
  crashed halfway doesn't poison the next.
- **Configured from the environment.** Read the DSN from an environment variable, and skip
  (`t.Skip`) when it isn't set, so `go test ./...` on a laptop with no database still
  passes.
- **Skipped under `-short`.** `testing.Short()` is true when you run `go test -short`.
  The convention: `-short` is the fast loop, without it you get everything that can run.

Running several statements from one setup file needs the MySQL driver's
`multiStatements=true` DSN option. Only use it on test connections: on an app connection it
widens what a SQL injection can do.

### Flags worth knowing

```bash
go test ./...                         # everything that isn't skipped
go test -short ./...                  # the fast loop
go test -run 'TestLogin/wrong' -v ./cmd/web
go test -count=1 ./...                # bypass the test cache
go test -race ./...                   # the race detector (needs cgo and a C compiler)
go test -cover ./...                  # statement coverage per package
go test -coverprofile=c.out ./cmd/web && go tool cover -func=c.out   # per function
go tool cover -html=c.out             # see the untested lines
```

### Data race vs race condition

A **data race** is two goroutines accessing the same memory at the same time, at least one
writing, with no synchronisation. It's undefined behaviour in the Go memory model and
`-race` detects it when it happens during the run. A **race condition** is a logic bug where
the outcome depends on timing, even if every access is synchronised: two signups for the
same email both passing a "SELECT first" check (l11). The race detector can't see that kind;
only design (a unique index) fixes it.

## Try it

In a scratch package, write a tiny middleware and test it both ways:

```go
func requireJSON(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Content-Type") != "application/json" {
			http.Error(w, "want JSON", http.StatusUnsupportedMediaType)
			return
		}
		next.ServeHTTP(w, r)
	})
}
```

Test it with a recorder (does `next` run? what status?), then with `httptest.NewServer` and
`http.Post`. Run with `-v` and look at how sub-test names appear, then `-run` one of them.
Finally add `-cover` and open the HTML coverage report.

In the challenge, `../../lib-notebin/db test-dsn` (from `challenge/`) prints the integration
DSN. From `work/`:

```bash
NOTEBIN_TEST_DSN="$(../../../lib-notebin/db test-dsn)" go test -v -count=1 ./internal/models/...
```

## Common mistakes

- **`-race requires cgo; enable cgo by setting CGO_ENABLED=1`** or a missing `gcc`. Install
  a C compiler; don't set `CGO_ENABLED=0` in the test environment.
- **The end-to-end test gets `303` where it expected `200`.** The client is following, or
  not following, redirects differently than you think; set `CheckRedirect` explicitly.
- **`400 Bad Request` on every POST in tests.** The CSRF token wasn't extracted, was
  extracted still HTML-escaped, or the cookie jar is missing so the session (and its token)
  is new on each request.
- **`Error 1044 (42000): Access denied for user 'test_web'...`** in setup. The test account
  only has rights on the test database; check the DSN's database name.
- **`Error 1064 ... near 'CREATE TABLE'`** running a setup file: several statements in one
  `Exec` without `multiStatements=true`.
- **Tests pass alone but fail together**: shared state (a package-level fake with a map,
  rows left by an earlier test). Build fresh fixtures per test.
- **Cached results hide a change to the database.** `(cached)` in the output: use
  `-count=1` for integration runs.

## Check yourself

1. When do you use `t.Fatalf` instead of `t.Errorf`?
2. What does an end-to-end test through the real router catch that a handler test with
   `NewRecorder` can't?
3. Why declare the model interface in `cmd/web` rather than next to the model in
   `internal/models`?
4. Why does the integration test account have rights the app account must not, and why is
   it a separate database?
5. Your suite passes with `-race`. Can it still have a race condition? Give an example.
6. Coverage of `cmd/web` is 85%. What does that tell you, and what doesn't it?

<details>
<summary>Answers</summary>

1. When the rest of the test can't meaningfully run: setup failed, a value you're about to
   dereference is nil. Otherwise `Errorf`, so one run reports every failing check.
2. Wiring: a route that isn't registered, middleware in the wrong order or missing, session
   and CSRF behaviour across requests, templates that fail to render.
3. The consumer knows which methods it needs; keeping the interface small and local lets
   tests fake just that, and the model package stays free of interfaces nobody else uses.
   Go's implicit satisfaction makes this work without the model importing anything.
4. Tests create and drop tables (DDL), which would let an injection in the app destroy the
   schema. A separate database means a test run, or a bug in teardown, can't touch real
   data.
5. Yes. The race detector finds unsynchronised memory access. A check-then-act on the
   database (SELECT, then INSERT if absent) is a race condition with no data race in Go.
6. That 85% of statements ran during tests. It says nothing about whether the tests checked
   the results, or about the cases (boundaries, error paths) inside lines that ran.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 13 (testing: unit tests and sub-tests, handlers and
  middleware, end-to-end, customising test runs, mocking, forms, integration tests,
  coverage).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 15 (writing tests: table tests, `httptest`,
  integration tests and build tags, the race checker), ch. 7 (interfaces are satisfied
  implicitly; accept interfaces, return structs).
- [testing](https://pkg.go.dev/testing), [net/http/httptest](https://pkg.go.dev/net/http/httptest),
  [net/http/cookiejar](https://pkg.go.dev/net/http/cookiejar),
  [`go help testflag`](https://pkg.go.dev/cmd/go#hdr-Testing_flags).
- [The Go Memory Model](https://go.dev/ref/mem) and the
  [race detector article](https://go.dev/doc/articles/race_detector).
- Go blog: [The cover story](https://go.dev/blog/cover),
  [Using Subtests and Sub-benchmarks](https://go.dev/blog/subtests).
