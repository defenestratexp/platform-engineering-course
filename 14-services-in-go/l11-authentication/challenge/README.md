# l11 challenge: accounts for notebin

**Type:** build to a contract. **Time:** about 4 hours. **Needs:** Go 1.25+, Docker, curl.

notebin serves HTTPS and keeps sessions in MySQL (l10). Right now anyone can create a note.
Add accounts: signup, login, logout, protected pages and CSRF protection on every form.

## The task

**Database.** Add a `users` table to `notebin` with at least `name`, `email` (unique),
`hashed_password` and `created`. The app's `web` account can't create tables (l04), so write
the migration as a SQL file in `work/db/` and apply it as an administrator:

```bash
../../lib-notebin/db root < work/db/<your file>.sql
```

**Routes and behaviour.** Everything is over HTTPS.

| Request | Response |
|---|---|
| `GET /user/signup` | `200`, a form with fields `name`, `email`, `password` and a hidden `csrf_token` |
| `POST /user/signup`, valid | `303` to `/user/login`, with a flash message. The password is stored with **bcrypt, cost 12 or more** |
| `POST /user/signup`, invalid | `422` and the form again. Invalid means: no name; an email that isn't a plain address like `ann@example.com`; a password under 8 characters; an email that already has an account |
| `GET /user/login` | `200`, a form with `email`, `password`, `csrf_token` |
| `POST /user/login`, wrong email or password | `422`, and the page must not differ between "unknown email" and "wrong password" (apart from the token and what the user typed) |
| `POST /user/login`, correct | `303` (to `/note/create` for now), and the **session token changes** |
| `POST /user/logout` | renews the session token, logs out, `303` to `/` |
| `GET /user/logout` | `404` or `405`: logging out needs a POST |
| `GET` or `POST /note/create` when not logged in | `303` to `/user/login` (a `POST` may get the CSRF `400` first) |
| `GET /note/create` when logged in | `200` with `Cache-Control: no-store` |
| any `POST` without the right `csrf_token` | `400` (missing, or a value that isn't this session's token) |

Every form the app renders, including the logout button, carries the hidden `csrf_token`
field. Any CSRF design that meets the table passes; a per-session token you generate with
`crypto/rand` and compare in constant time is enough. `http.CrossOriginProtection` is a good
extra layer. (`justinas/nosurf` is not vendored; there's no network in the grader.)

`golang.org/x/crypto` (for `bcrypt`) is already in `work/vendor/` with the MySQL driver and
scs. Import it and build; don't run `go mod tidy` (it would try to download, and would drop
modules you haven't imported yet).

## Setup

```bash
./setup.sh        # copies the starter to work/, rebuilds the lab database (stage: sessions),
                  # and writes a self-signed certificate to work/assets/tls/
cd work
go run ./cmd/web -dsn "$(../../../lib-notebin/db dsn)"
```

Open `https://localhost:4000/` and accept the self-signed certificate.

## Done when

```bash
./verify.sh       # from challenge/
```

It checks that the `users` table exists, signs up a throwaway user (deleted afterwards),
reads the stored hash and its cost, checks the CSRF rejections, the session token change at
login, the protected routes and logout.

And you can defend each CSRF layer you kept: what it stops, and what it lets through.

## Rules

- **No AI assistance.** Package docs, the OWASP cheat sheets and the tutorial are your
  references.
- Don't edit `verify.sh`, `starter/` or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes the lab database container; work/ is kept
```
