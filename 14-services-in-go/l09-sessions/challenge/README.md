# l09 challenge: sessions and a flash message

**Type:** build to a contract. **Time:** about 1.5 hours. **Needs:** Go 1.25+, curl, Docker
(for the lab database).

The starter in `work/` is notebin at the end of l08: a validated create form that redirects
to the new note. After a successful save, the next page should say so, once. That needs a
session, and the session has to live in MySQL.

## The task

1. **A `sessions` table** in the `notebin` database, in the shape the scs MySQL store
   expects (see its README). The app's `web` account can't create tables, so write the
   migration as a SQL file in `work/db/` and apply it as an administrator:

   ```bash
   ../../lib-notebin/db root < work/db/<your file>.sql      # from challenge/
   ```

2. **A session manager** backed by that table, with a 12-hour lifetime, loaded and saved on
   dynamic pages only. **Static files must never set a cookie.**
3. **The session cookie is `HttpOnly`.**
4. **A flash message:** after a successful `POST /note/create`, the page the redirect leads
   to shows exactly the text **`Note saved.`**, once. Reloading that page doesn't show it
   again.
5. Sessions **survive an app restart**: that is what the MySQL store is for.

`work/vendor` already contains `github.com/alexedwards/scs/v2` and
`github.com/alexedwards/scs/mysqlstore` (they are listed in `go.mod` even though the starter
doesn't import them yet). Go builds from `vendor/` automatically. Don't run `go mod tidy`:
it would drop them, and without network access it can't fetch them back. If you do change
modules with network access, finish with `go mod vendor`.

## Setup

```bash
./setup.sh        # copies the starter to work/, recreates the lab database (course-m14-mysql)
cd work
go run ./cmd/web -dsn "$(../../../lib-notebin/db dsn)"
```

`setup.sh` rebuilds the lab database (MySQL in a container on `127.0.0.1:33061`) as this
lesson starts: the notes table and the `web` account, and no sessions table. From
`challenge/`: `../../lib-notebin/db dsn` prints the app's DSN, `db root` is a mysql client as
root (for migrations), `db web` is one as the app user.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh
```

It checks the table exists, creates a note, checks the cookie and the session row,
**restarts your app**, follows the redirect with the same cookie (the flash must be there),
reloads (it must be gone), and requests a static file with no cookies (no `Set-Cookie`
allowed). Notes it creates are deleted afterwards.

And you can say what an attacker gets from stealing the cookie, compared with reading a row
of the table.

## Rules

- **No AI assistance.** The tutorial, `go doc` on the vendored packages
  (`go doc github.com/alexedwards/scs/v2`) and the scs README.
- Don't edit `verify.sh`, `starter/`, or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes the lab database container; work/ is kept
```
