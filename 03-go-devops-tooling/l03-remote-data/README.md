# l03 Remote data: REST clients done right, `database/sql`, and a first look at gRPC

By the end you can write an HTTP API client that always finishes, retries only what is safe to
retry, honours `429` and `Retry-After`, and walks every page of a paginated API; use
`database/sql` without leaking connections or opening the door to SQL injection; and read a
gRPC client call and know what each part does.

## Why it matters on a platform team

Platform tools are mostly clients: of a cloud API, a CMDB, a ticketing system, a metrics
backend, a database. When those clients are careless, they cause incidents in systems they
don't own. A sync job that retries a `POST` creates duplicate tickets. One that ignores
`Retry-After` gets the whole team's API key throttled. One that forgets `rows.Close()`
exhausts the database's connection limit at 3 a.m. One that has no deadline hangs a CI
pipeline for six hours.

## Concepts

### Shape of a good API client

```go
type Client struct {
	base  *url.URL
	http  *http.Client
	token string
}

func NewClient(base, token string) (*Client, error) {
	u, err := url.Parse(base)
	if err != nil {
		return nil, err
	}
	return &Client{
		base:  u,
		http:  &http.Client{Timeout: 10 * time.Second}, // a ceiling for every request
		token: token,
	}, nil
}

func (c *Client) do(ctx context.Context, method, path string, q url.Values, body io.Reader) (*http.Response, error) {
	u := c.base.JoinPath(path) // not path.Join: that collapses "https://" to "https:/"
	u.RawQuery = q.Encode()
	req, err := http.NewRequestWithContext(ctx, method, u.String(), body)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+c.token)
	req.Header.Set("Accept", "application/json")
	return c.http.Do(req)
}
```

Points that matter:

- **One `http.Client`**, reused. It owns the connection pool (module 01, l11).
- **Two deadlines.** `Client.Timeout` bounds each attempt. The caller's `ctx` bounds the whole
  operation, including retries and waits between them. When either expires, `Do` returns an
  error that wraps `context.DeadlineExceeded` or `context.Canceled`.
- **Build URLs with `net/url`.** `url.Values.Encode` escapes query parameters; string
  concatenation turns a page token containing `&` or `+` into a different query.
- **Credentials from the environment or a file**, not from a flag: flags show up in `ps` and
  in shell history.

### Status codes are data, not errors

`client.Do` returns `err == nil` for a `404` or a `500`. Decide what each class means:

```go
type APIError struct {
	Status int
	Body   string
}

func (e *APIError) Error() string { return fmt.Sprintf("api: %d: %s", e.Status, e.Body) }

func check(resp *http.Response) error {
	if resp.StatusCode >= 200 && resp.StatusCode < 300 {
		return nil
	}
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 4<<10)) // keep a little of the body for the message
	return &APIError{Status: resp.StatusCode, Body: strings.TrimSpace(string(b))}
}
```

Callers can then use `errors.As(err, &apiErr)` and look at `apiErr.Status`.

### Which failures to retry

Retrying is only correct when doing the request twice has the same effect as doing it once:
the request is **idempotent**. HTTP defines `GET`, `HEAD`, `OPTIONS`, `PUT` and `DELETE` as
idempotent. `POST` and `PATCH` are not: a `POST /tickets` that timed out may have created the
ticket, and sending it again creates a second one.

| Outcome | Retry an idempotent request? |
|---|---|
| connection refused, reset, timeout (no response) | yes |
| `429 Too Many Requests` | yes, after `Retry-After` |
| `502`, `503`, `504` (and usually `500`) | yes, with backoff |
| `400`, `401`, `403`, `404`, `409`, `422` | **no**: the same request will fail the same way |
| `context.Canceled` from your own `ctx` | **no**: someone asked you to stop |

To make a `POST` safely retryable, many APIs accept an **idempotency key**: a unique value the
client generates once per logical operation and sends on every attempt
(`Idempotency-Key: 6f1c...`). The server stores the key with the result and answers repeats
with the stored result instead of acting again. The key must be the **same** across retries
of one operation and **different** for the next operation.

### Backoff, jitter and `Retry-After`

```go
func backoff(attempt int) time.Duration {
	d := 100 * time.Millisecond << attempt // 100ms, 200ms, 400ms, ...
	if d > 5*time.Second || d <= 0 {
		d = 5 * time.Second
	}
	return d/2 + rand.N(d/2) // "equal jitter": between d/2 and d (math/rand/v2)
}

func retryAfter(resp *http.Response) (time.Duration, bool) {
	v := resp.Header.Get("Retry-After")
	if v == "" {
		return 0, false
	}
	if s, err := strconv.Atoi(v); err == nil && s >= 0 {
		return time.Duration(s) * time.Second, true
	}
	if t, err := http.ParseTime(v); err == nil { // the other allowed form is an HTTP date
		return max(time.Until(t), 0), true
	}
	return 0, false
}

func sleep(ctx context.Context, d time.Duration) error {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-t.C:
		return nil
	}
}
```

- **Exponential** growth spreads retries out while a dependency recovers.
- **Jitter** (randomness) stops a thousand clients that failed together from retrying
  together and knocking the service over again.
- **`Retry-After`** is the server telling you exactly when to come back. When present, use
  it instead of your own backoff.
- **A cap on attempts** (and on total time, via `ctx`) so a dead dependency fails fast enough
  for someone to notice.
- **Sleep with `select` on `ctx.Done()`**, never `time.Sleep`, so Ctrl-C or a deadline cuts the
  wait short.
- **Drain and close every failed response** before retrying, or each attempt leaks a
  connection.

A request body is a stream that the first attempt consumed. For a retry you need a fresh one:
build a new request per attempt from a `[]byte`, or rely on `req.GetBody`, which
`http.NewRequest` sets for `*bytes.Reader`, `*bytes.Buffer` and `*strings.Reader` bodies.

Module 03 l07 goes deeper (rate limiters, retry budgets, circuit breakers).

### Pagination

APIs return large collections in pages. The common styles:

| Style | Request | Weakness |
|---|---|---|
| page number | `?page=3&per_page=100` | items added or removed while you page shift everything: you skip or repeat items |
| offset | `?offset=200&limit=100` | same, and deep offsets are slow for the server |
| cursor / page token | `?page_token=eyJp...` | none of those: the token encodes "where you were" |
| `Link` header | `Link: <...?page=4>; rel="next"` | you must parse the header (GitHub style) |

For tokens: treat the token as **opaque** (don't parse or build it), pass it back exactly
(escaped through `url.Values`), and stop when the response has no next token. Guard against
a server bug that returns the same token forever: stop with an error if you see a token
twice.

Write the result only after **all** pages succeeded, and write it atomically (l01). A sync
that fails on page 7 must not leave a file holding pages 1-6 that the next job reads as
"the inventory".

### `database/sql`

`database/sql` is a generic interface; a **driver** registers itself under a name through an
import for side effects:

```go
import (
	"database/sql"
	_ "github.com/jackc/pgx/v5/stdlib" // registers driver "pgx"
)

db, err := sql.Open("pgx", os.Getenv("DATABASE_URL"))
if err != nil {
	return err // only a malformed argument; nothing has connected yet
}
defer db.Close()
ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
defer cancel()
if err := db.PingContext(ctx); err != nil {
	return fmt.Errorf("database unreachable: %w", err)
}
```

- **`sql.Open` doesn't connect.** A wrong host is only discovered at the first query, so
  ping at start-up.
- **`*sql.DB` is a pool**, safe for concurrent use. Create one per database for the life of
  the program. Size it: `db.SetMaxOpenConns(10)`, `db.SetMaxIdleConns(5)`,
  `db.SetConnMaxLifetime(30 * time.Minute)`. A hundred replicas with an unlimited pool each
  can exceed the server's `max_connections`.
- **Placeholders, never string formatting.** `db.QueryContext(ctx, "SELECT ... WHERE team =
  $1", team)` (Postgres uses `$1`, MySQL and SQLite `?`). The value travels separately from
  the SQL text, so `'; DROP TABLE hosts; --` is just a strange team name.
- **Rows hold a connection until closed:**

  ```go
  rows, err := db.QueryContext(ctx, "SELECT id, name FROM hosts WHERE region = $1", region)
  if err != nil {
  	return err
  }
  defer rows.Close() // after the error check: rows is nil on error
  for rows.Next() {
  	var id, name string
  	if err := rows.Scan(&id, &name); err != nil {
  		return err
  	}
  }
  return rows.Err() // an error that ended the loop early shows up only here
  ```

- **One row:** `db.QueryRowContext(...).Scan(...)` returns `sql.ErrNoRows` when nothing
  matched. That's often not a failure; check for it with `errors.Is`.
- **Writes:** `db.ExecContext` returns a `sql.Result` (`RowsAffected`).
- **NULL** can't go into a `string`. Scan into `sql.NullString` or the generic
  `sql.Null[string]` (Go 1.22) and check `.Valid`.
- **Prepared statements** (`db.PrepareContext`) parse a query once for many executions. Close
  them when done.
- **Transactions:** `tx, err := db.BeginTx(ctx, nil)`, then `defer tx.Rollback()` (a no-op
  after a successful commit), do the work through `tx`, and finish with `tx.Commit()`,
  checking its error. Never mix `db` and `tx` calls inside one transaction: `db` uses a
  different connection.

### gRPC in one page

gRPC is RPC over HTTP/2 with **Protocol Buffers**: a `.proto` file declares messages and
services, and a code generator produces a typed Go client and server interface.

```proto
service Inventory {
  rpc GetHost(GetHostRequest) returns (Host);
}
```

The client side of a call looks like this (the `pb` package is the generated code):

```go
conn, err := grpc.NewClient("inventory.example.com:443",
	grpc.WithTransportCredentials(credentials.NewTLS(&tls.Config{})))
if err != nil {
	return err
}
defer conn.Close()
client := pb.NewInventoryClient(conn)

ctx, cancel := context.WithTimeout(ctx, 2*time.Second) // the deadline travels to the server
defer cancel()
host, err := client.GetHost(ctx, &pb.GetHostRequest{Id: "h-042"})
if status.Code(err) == codes.NotFound {
	// a typed status code instead of an HTTP status
}
```

What carries over from REST: one long-lived connection object, a deadline on every call,
classifying errors before retrying (`Unavailable` and `ResourceExhausted` are retryable,
`InvalidArgument` and `NotFound` are not). What's different: the schema is enforced by
generated code, the deadline propagates to the server automatically, and the wire format is
binary. Module 14 builds a full gRPC service.

## Try it

A flaky server and a client with a retry loop, in one program using `httptest`:

```bash
mkdir -p /tmp/remtry && cd /tmp/remtry && go mod init example.com/remtry
cat > main.go <<'EOF'
package main

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"time"
)

func main() {
	var calls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch calls.Add(1) {
		case 1:
			w.Header().Set("Retry-After", "1")
			http.Error(w, "slow down", http.StatusTooManyRequests)
		case 2:
			http.Error(w, "try again", http.StatusServiceUnavailable)
		default:
			fmt.Fprintln(w, `{"hosts":[]}`)
		}
	}))
	defer srv.Close()

	client := &http.Client{Timeout: 2 * time.Second}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	start := time.Now()
	for attempt := 0; attempt < 5; attempt++ {
		req, _ := http.NewRequestWithContext(ctx, http.MethodGet, srv.URL+"/v1/hosts", nil)
		resp, err := client.Do(req)
		if err != nil {
			fmt.Println("error:", err)
			return
		}
		body, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		fmt.Printf("%5dms attempt %d: %d %s", time.Since(start).Milliseconds(), attempt+1, resp.StatusCode, body)
		if resp.StatusCode < 300 {
			return
		}
		wait := 200 * time.Millisecond << attempt
		if resp.Header.Get("Retry-After") == "1" {
			wait = time.Second
		}
		time.Sleep(wait) // fine for a demo; real code selects on ctx.Done()
	}
}
EOF
go run .
```

Expect three attempts: a `429` at about 0 ms, a `503` about one second later (the
`Retry-After`), and a `200` a few hundred milliseconds after that. Then:

1. Make the server always return `503`, and the context timeout `1*time.Second`. What error
   do you get, and from which attempt? (Hint: `time.Sleep` doesn't know about `ctx`.)
2. Replace `time.Sleep` with the `sleep(ctx, d)` helper from the tutorial and compare.
3. Change the handler to sleep 5 s on the first call. Which timeout fires?

Optional, with a pure-Go SQLite driver (downloads a module):

```bash
cd /tmp/remtry && go get modernc.org/sqlite
cat > db.go <<'EOF'
//go:build ignore

package main

import (
	"context"
	"database/sql"
	"fmt"

	_ "modernc.org/sqlite"
)

func main() {
	ctx := context.Background()
	db, err := sql.Open("sqlite", "file:demo.db")
	if err != nil {
		panic(err)
	}
	defer db.Close()
	db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS hosts (id TEXT PRIMARY KEY, team TEXT)`)
	db.ExecContext(ctx, `INSERT OR REPLACE INTO hosts VALUES (?, ?), (?, ?)`, "h-1", "web", "h-2", "x'; DROP TABLE hosts; --")
	rows, err := db.QueryContext(ctx, `SELECT id, team FROM hosts ORDER BY id`)
	if err != nil {
		panic(err)
	}
	defer rows.Close()
	for rows.Next() {
		var id, team string
		rows.Scan(&id, &team)
		fmt.Printf("%s %q\n", id, team)
	}
	fmt.Println("rows.Err:", rows.Err())
}
EOF
go run db.go
```

The hostile team name is stored as plain text and the table survives, because it was passed
as a parameter. `rm -rf /tmp/remtry` when done.

## Common mistakes

- **Retrying a `POST` without an idempotency key**: duplicate records, double-sent
  notifications.
- **Retrying a `401` or `404`**: the same request fails the same way, five times slower.
- **Ignoring `Retry-After`** and hammering a rate-limited API, which often extends the
  penalty.
- **`time.Sleep` between retries**: Ctrl-C and deadlines can't interrupt it.
- **Not draining and closing failed responses** before retrying: connection leaks.
- **Writing partial results** when a later page fails.
- **`defer rows.Close()` before checking the query error** (`nil` pointer panic), or
  forgetting `rows.Err()` after the loop.
- **`fmt.Sprintf` to build SQL**: injection.
- **A new `sql.DB` or `http.Client` per request**: no pooling, too many connections.

## Check yourself

1. A `GET` returns `503`, a `POST` returns `503`, and a `GET` returns `403`. Which do you
   retry, and why?
2. What is an idempotency key, and what must be true of it across retries?
3. Your client has `Client.Timeout: 5s` and the caller's context has a 20 s deadline. Each
   attempt hangs. Roughly how many attempts happen, and what bounds the total?
4. Why is a page token more reliable than `?page=N` when the collection is changing?
5. `sql.Open` succeeded but the first query fails with `connection refused`. Why didn't
   `Open` catch it, and what should the program have done?
6. What happens to the connection behind `rows` if the loop returns early and nobody calls
   `rows.Close()`?

<details>
<summary>Answers</summary>

1. Retry the `GET`/`503` (idempotent, temporary failure). Retry the `POST`/`503` only if it
   carries an idempotency key the server honours; otherwise the first attempt may already
   have taken effect. Don't retry the `403`: permissions won't change between attempts.
2. A unique value generated once per logical operation and sent with every attempt of it. The
   server remembers the key and returns the stored result for repeats. It must be identical
   on every retry of one operation and new for the next operation.
3. About four (5 s each, plus backoff waits), then the context deadline cancels the in-flight
   attempt or the wait. `Client.Timeout` bounds each attempt; the context bounds the total.
4. A page number is a position, and positions shift when items are inserted or deleted, so
   you skip or repeat items. A token encodes where you were (for example, the last ID seen),
   so the next page continues from that point.
5. `sql.Open` only validates its arguments and prepares the pool; it doesn't dial. Call
   `db.PingContext` with a timeout at start-up to fail fast.
6. It stays checked out of the pool. Enough of those and every later query waits for a free
   connection (or the database hits its connection limit).

</details>

## Further reading

- *Go for DevOps* (John Doak, David Justice): ch. 6, "Interacting with Remote Data Sources".
- *Powerful Command-Line Applications in Go* (Ricardo Gerardi): ch. 8, "Talking to REST APIs"
  (client timeouts, `httptest` servers and mocks) and ch. 10, "Persisting Data in a SQL
  Database" (`database/sql`, prepared statements, `NULL` handling).
- Package docs: [net/http](https://pkg.go.dev/net/http) (`Client`, `NewRequestWithContext`,
  `Request.GetBody`), [net/url](https://pkg.go.dev/net/url) (`URL.JoinPath`, `Values`),
  [database/sql](https://pkg.go.dev/database/sql), [math/rand/v2](https://pkg.go.dev/math/rand/v2).
- Go docs: [Accessing relational databases](https://go.dev/doc/database/) (the official
  `database/sql` tutorial series).
- [RFC 9110](https://www.rfc-editor.org/rfc/rfc9110) sections 9.2.2 (idempotent methods) and
  10.2.3 (`Retry-After`); [RFC 6585](https://www.rfc-editor.org/rfc/rfc6585) (`429`).
- gRPC: [Basics tutorial for Go](https://grpc.io/docs/languages/go/basics/),
  [status codes](https://grpc.io/docs/guides/status-codes/),
  [deadlines](https://grpc.io/docs/guides/deadlines/).
