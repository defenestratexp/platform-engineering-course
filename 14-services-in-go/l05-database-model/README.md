# l05 A connection pool and a data model

By the end you can connect a Go service to MySQL through `database/sql`, prove at start-up
that the database is usable, run single-row, multi-row and write queries safely with
placeholders and timeouts, keep all SQL inside a small model package, and turn "no such row"
into an error your handlers can test for without knowing anything about SQL.

## Why it matters on a platform team

Database access is where services fall over in production: a pool with no limits opens a
thousand connections during a traffic spike and takes the database down for everyone; a
forgotten `rows.Close` leaks connections until the pool is empty and every request hangs; a
query without a deadline holds a request open forever. These bugs show up as platform
incidents ("the database is slow"), so platform engineers end up reading this code. Knowing
what a `*sql.DB` really is makes those reviews quick.

## Concepts

### `database/sql` and drivers

`database/sql` is the standard interface; it knows nothing about MySQL. A **driver**
package implements it and registers itself under a name in its `init` function. You import
the driver only for that side effect, with the blank identifier:

```go
import (
	"database/sql"

	_ "github.com/go-sql-driver/mysql" // registers "mysql"
)
```

Your code then talks only to `database/sql`, and switching driver is (mostly) one import.

### `sql.Open` doesn't connect

```go
db, err := sql.Open("mysql", dsn)
```

`Open` checks that the driver exists and that the DSN parses. It opens **no** connection.
The first query, or an explicit `db.PingContext(ctx)`, is when the network is touched and a
wrong password or unreachable host shows up. A service that skips the ping starts happily,
reports healthy, and fails its first real request. Ping at start-up, with a timeout, and
exit non-zero if it fails: a crash loop with a clear log line is far easier to diagnose
than a server that answers every request with a 500.

### A `*sql.DB` is a pool

`*sql.DB` isn't a connection; it's a pool of them, safe for concurrent use by every
goroutine. Create one at start-up, share it, and close it at shutdown. Each query borrows a
connection and returns it when done. The knobs:

| Setting | What it limits |
|---|---|
| `SetMaxOpenConns(n)` | connections in use plus idle. Default: unlimited |
| `SetMaxIdleConns(n)` | idle connections kept for reuse. Default: 2 |
| `SetConnMaxLifetime(d)` | how long one connection may live before it's replaced |
| `SetConnMaxIdleTime(d)` | how long an idle one may sit unused |

Do the arithmetic for production: three replicas with `MaxOpenConns(25)` can hold 75
connections. If MySQL's `max_connections` is 151 and two other services share it, that's
your budget. A lifetime of a few minutes lets connections move to a new primary after a
failover and stay under any idle timeout a proxy or load balancer enforces.

### The DSN

The MySQL driver's data source name looks like:

```
user:password@tcp(host:3306)/dbname?parseTime=true
```

`parseTime=true` makes the driver scan `DATETIME` columns into `time.Time`; without it you
get `[]byte` and a scan error (`unsupported Scan, storing driver.Value type []uint8 into
type *time.Time`). The password is in the DSN, so the DSN is a secret: pass it in, never
commit it, and never log it.

### Three ways to run SQL

```go
// No rows back: INSERT, UPDATE, DELETE.
res, err := db.ExecContext(ctx, "UPDATE incidents SET closed_at = UTC_TIMESTAMP() WHERE id = ?", id)
n, _ := res.RowsAffected()

// Exactly one row (or none).
var summary string
err = db.QueryRowContext(ctx, "SELECT summary FROM incidents WHERE id = ?", id).Scan(&summary)
if errors.Is(err, sql.ErrNoRows) { /* not there */ }

// Many rows.
rows, err := db.QueryContext(ctx, "SELECT id, summary FROM incidents ORDER BY id DESC LIMIT 20")
if err != nil {
	return err
}
defer rows.Close()
for rows.Next() {
	var id int
	var s string
	if err := rows.Scan(&id, &s); err != nil {
		return err
	}
	// use id, s
}
return rows.Err()
```

Rules that matter:

- **`?` placeholders, always.** The driver sends the statement and the values separately
  (or escapes them correctly), so a value can never become SQL. Building SQL with
  `fmt.Sprintf` or `+` is how injection happens.
- **`defer rows.Close()`** right after the error check. Until rows are closed, the
  connection is held. Leak a few hundred and the pool is empty.
- **`rows.Err()` after the loop.** `Next` returns false both at the end and on an error
  (a dropped connection mid-result). Only `Err` tells you which.
- **`QueryRow` defers its error to `Scan`.** There is no separate error to check.
- **`LastInsertId`** on the `Exec` result gives an `AUTO_INCREMENT` id in MySQL.

### Contexts and timeouts

Every method has a `...Context` form. Give each statement a deadline,
`context.WithTimeout(ctx, 3*time.Second)`, and a stuck query returns
`context deadline exceeded` instead of holding a goroutine and a connection forever. In
handlers the natural parent is `r.Context()`, which is also cancelled when the client goes
away.

### A model package, and errors that mean something

Keep SQL in one package (here, `internal/models`) behind a type with methods named after
what the app wants, not after SQL. The handler asks for "note 7" and gets a note or an
error. When the row doesn't exist, the model returns its **own** sentinel error, defined
once:

```go
var ErrNotFound = errors.New("store: not found")
```

and the handler checks `errors.Is(err, store.ErrNotFound)` to choose a 404. The handler
never imports `database/sql` and never sees `sql.ErrNoRows`, so the storage can change
without touching the HTTP layer. Business rules that belong to the data, such as "expired
rows don't exist as far as the app is concerned", go in the query.

### Transactions, briefly

When several statements must succeed or fail together, use `tx, err := db.BeginTx(ctx,
nil)`, run them on `tx`, `defer tx.Rollback()` (harmless after a commit), and finish with
`tx.Commit()`. All of a transaction's statements run on one connection.

### Modules, `go.sum` and vendoring

Adding the driver adds a `require` line to `go.mod` and checksums to `go.sum`. `go.sum` is
how the toolchain proves later that the downloaded code is byte-for-byte what you first
got. `go mod vendor` copies every dependency into `vendor/`; when that directory exists,
`go build` uses it automatically (`-mod=vendor`) and needs no network. That's how this
course's starters work offline. `go mod tidy` adds and removes requirements to match your
imports, and needs the network to fetch anything missing.

## Try it

Against the lab database (after `./setup.sh` in the challenge), a scratch program in its own
directory:

```go
package main

import (
	"context"
	"database/sql"
	"fmt"
	"log"
	"os"
	"time"

	_ "github.com/go-sql-driver/mysql"
)

func main() {
	db, err := sql.Open("mysql", os.Getenv("DSN"))
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println("open ok, nothing connected yet; stats:", db.Stats().OpenConnections)

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if err := db.PingContext(ctx); err != nil {
		log.Fatal("ping: ", err)
	}
	var now time.Time
	if err := db.QueryRowContext(ctx, "SELECT UTC_TIMESTAMP()").Scan(&now); err != nil {
		log.Fatal(err)
	}
	fmt.Println("server time (UTC):", now, "open conns:", db.Stats().OpenConnections)
}
```

```bash
go mod init example.com/scratch && go get github.com/go-sql-driver/mysql   # needs network
DSN="$(../../lib-notebin/db dsn)" go run .
DSN="web:wrong@tcp(127.0.0.1:33061)/notebin?parseTime=true" go run .
# ping: Error 1045 (28000): Access denied for user 'web'@'172.17.0.1' (using password: YES)
```

Remove `?parseTime=true` from the DSN and watch the `Scan` into `time.Time` fail.

## Common mistakes

- **No ping at start-up.** The server starts, the readiness check (if any) passes, and the
  first user gets a 500 for a typo in the password.
- **`sql: Scan error on column index 3 ... unsupported Scan, storing driver.Value type
  []uint8 into type *time.Time`.** `parseTime=true` is missing from the DSN.
- **Pool exhaustion.** A `Query` whose `rows` are never closed (an early `return` before
  the `defer`, or no `defer` at all). Symptom: requests hang; `db.Stats().InUse` sits at
  `MaxOpenConns`.
- **`==` against `sql.ErrNoRows` after wrapping.** `fmt.Errorf("get: %w", err)` breaks `==`;
  `errors.Is` follows the chain.
- **`sql.Open` error checked, ping skipped,** then "but it said no error!".
- **Running `go mod tidy` offline** in a vendored project: it tries to download and fails,
  or removes a requirement you haven't imported yet.

## Check yourself

1. Which call first touches the network: `sql.Open`, `db.PingContext` or `db.QueryRowContext`?
   Which ones can do it?
2. Why is the driver imported with `_`?
3. What happens to the pool if a handler returns early without closing `rows`, a thousand
   times?
4. Why should the handler never see `sql.ErrNoRows`?
5. With three replicas and `SetMaxOpenConns(20)`, how many connections can the app hold on
   the database? What else do you need to know before you call that safe?
6. Why are placeholders safe where `fmt.Sprintf` isn't?

<details>
<summary>Answers</summary>

1. `Open` never does. `PingContext` and any query do, borrowing (or opening) a connection
   from the pool.
2. Only its `init` side effect is wanted: registering the `"mysql"` driver with
   `database/sql`. The blank import says that explicitly and keeps the compiler happy.
3. Each unclosed `rows` holds a connection. Once `MaxOpenConns` are held, every new query
   waits for one, forever or until its context expires.
4. It ties the HTTP layer to one storage library. The model translates it into its own
   `ErrNotFound`, so the handler only knows "not found" and the storage can change.
5.  1. You also need the server's `max_connections`, how many other clients share it, and
   whether a proxy in between has its own limit.
6. The value is sent as data, separately from the SQL text, so nothing in it is parsed as
   SQL. With `Sprintf` the value becomes part of the statement.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 4.2-4.9 (driver, modules, connection pool, models, single
  and multiple-record queries, transactions).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 9 (errors, sentinel errors, `errors.Is`), ch. 10
  (modules, `go.sum`, vendoring), ch. 14 (the context).
- Go documentation: [Accessing relational databases](https://go.dev/doc/database/),
  especially "Managing connections" and "Avoiding SQL injection risk".
- [database/sql](https://pkg.go.dev/database/sql),
  [go-sql-driver/mysql DSN parameters](https://github.com/go-sql-driver/mysql#dsn-data-source-name).
- [Go modules reference: vendoring](https://go.dev/ref/mod#vendoring).
