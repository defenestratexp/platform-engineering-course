# l14 challenge: a test suite for notebin

**Type:** build to a contract (you write tests, and make the app testable). **Time:** about 5
hours. **Needs:** Go 1.25+ with cgo and a C compiler (`gcc`) for `-race`, Docker, curl.

notebin works and has no tests. Give it a suite at every level, and make the code shape
that allows it.

## The task

**In the app:**

- Add `GET /ping`: `200` whenever the process can serve HTTP. It touches no database and no
  session (l19 makes it the liveness probe). The body is up to you.
- Make the handlers depend on **interfaces** for the notes and users models, declared where
  they're used, so tests can pass fakes.

**Tests:**

- **Unit tests**, table-driven with sub-tests: at least the friendly-date helper and the
  validation helpers.
- **Handler and middleware tests** with `httptest`: a test whose name starts with
  **`TestPing`**, and the security-headers middleware.
- **End-to-end tests** through the app's real top-level handler (router plus middleware),
  with a client that keeps cookies and doesn't follow redirects. Cover at least: viewing a
  note (found, not found, bad ids), signup (valid, each kind of invalid field, an email
  that's taken, a wrong or missing CSRF token), and the create page (anonymous vs logged
  in). These use fakes, so they need no database.
- **Integration tests** for the models in `internal/models`, against the lab's separate test
  database:
  - read the DSN from **`NOTEBIN_TEST_DSN`**,
  - **skip** under `go test -short`, and when the variable isn't set,
  - create the tables they need at the start of each test and **drop them afterwards**: the
    test database must be empty when they finish.

`setup.sh` creates that test database (`notebin_test`) and an account for it (`test_web`,
which may create and drop tables there and nowhere else). Its DSN, with
`multiStatements=true` already set:

```bash
../../lib-notebin/db test-dsn        # from challenge/
```

## The contract `verify.sh` checks

It runs your suite; it never reads your test code.

1. `go vet ./...` is clean.
2. `go test -race -short -count=1 -v ./...` (no `NOTEBIN_TEST_DSN`) passes, with **at least
   25** `=== RUN` lines (tests plus sub-tests), at least one `--- SKIP` (the integration
   tests), a test named `TestPing...`, and no data race.
3. Statement coverage of `./cmd/web` under `-short` is **at least 60%**.
4. `go test -count=1 -v ./internal/models/...` with `NOTEBIN_TEST_DSN` set passes, skips
   nothing, has at least one `--- PASS`, and leaves **no tables** in `notebin_test`.

## Setup

```bash
./setup.sh        # starter to work/, database at stage "test", TLS certificate in work/assets/tls/
cd work
go test ./...                                                     # nothing yet
NOTEBIN_TEST_DSN="$(../../../lib-notebin/db test-dsn)" go test -count=1 -v ./internal/models/...
```

## Done when

```bash
./verify.sh       # from challenge/
```

And you can explain the difference between a data race and a race condition, with an
example of each from this app.

## Rules

- **No AI assistance.** `go doc testing`, `go doc net/http/httptest`, `go help testflag` and
  the tutorial are your references.
- Standard library for tests (no assertion libraries are vendored).
- Don't edit `verify.sh`, `starter/` or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes the lab database container; work/ is kept
```
