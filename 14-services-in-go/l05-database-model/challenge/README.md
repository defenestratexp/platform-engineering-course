# l05 challenge: real notes from MySQL

**Type:** build to a contract. **Time:** about 2.5 hours. **Needs:** Go 1.25+, Docker, curl.

The database exists; the app still makes everything up. Connect it, put the SQL behind a
model, and serve real notes.

## The lab database

`./setup.sh` recreates the lab database container **`course-m14-mysql`** (MySQL 8.4 on
`127.0.0.1:33061`) in the state l04 ended in: database `notebin`, table `notes`
(`id`, `title`, `body`, `created`, `expires`) with a few seed rows, and the application
account `web` with row-level rights only. It's throwaway; teardown removes it.

```bash
../../lib-notebin/db dsn            # the DSN for the app, password included
../../lib-notebin/db web            # a mysql client as 'web' on notebin
../../lib-notebin/db root -e 'SELECT id, title, expires FROM notebin.notes'
```

Treat the DSN as a secret: pass it on the command line while you work
(`-dsn="$(../../../lib-notebin/db dsn)"` from `work/`), don't write it into a file.

## The task

`./setup.sh` copies the app as it stands after l03 into `work/`. The MySQL driver
`github.com/go-sql-driver/mysql` is already in `work/go.mod` and **vendored** in
`work/vendor/`, so builds need no network (`go build` uses `vendor/` automatically). Don't
run `go mod tidy` offline: it would drop the driver until you import it, and can't fetch
it back.

Change the app so that:

- A **`-dsn`** flag takes the data source name; `web -help` lists it. `-addr` still works.
- At start-up the app proves the database is usable. With a DSN it can't use (a wrong
  password, for example) it logs the reason at **ERROR** and **exits non-zero** within a few
  seconds, instead of starting a server that can't work.
- All SQL lives in a model package under `internal/`, with operations to insert a note, get
  one by id, and list the latest ten. **Expired notes are never returned.** "Not found" is
  an error the model defines; handlers never see `database/sql`'s errors.
- `GET /note/view/{id}` shows that note (its title must be in the body). A missing or
  expired id is a `404`. Ids that aren't positive integers are still `404`.
- `POST /note/create` (there is no form yet) inserts a note of your choosing that expires
  in the future, and answers **`303 See Other`** with `Location: /note/view/<new id>`. That
  page then shows the new note.
- `GET /` may stay a placeholder; l06 renders the list properly.

Every query uses placeholders and has a timeout. Set pool limits you can justify, and write
the justification in `MY-NOTES.md`.

`verify.sh` runs the app once with a wrong password (it must exit non-zero with an ERROR
line), then with the real DSN, and checks the routes above, including a note it inserts
already expired. It deletes the rows it creates.

## Setup

```bash
./setup.sh
cd work
go run ./cmd/web -dsn="$(../../../lib-notebin/db dsn)"
```

## Done when

```bash
cd ..
./verify.sh       # exit 0 = PASS
```

And you can explain what a `*sql.DB` is, and why the app exits when the ping fails.

## Rules

- **No AI assistance.** `go doc database/sql`, the Go database guide and the tutorial are
  your references.
- Don't edit `verify.sh` or `starter/`. Work only in `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes course-m14-mysql; work/ stays
```
