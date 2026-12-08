# l15 challenge: debug mode, a JSON API and account pages

**Type:** build to a contract. **Time:** about 4 hours. **Needs:** Go 1.25+, Docker, curl,
Python 3 (the grader parses your JSON with it).

notebin has accounts, tests and a single binary. Add five features without step-by-step
instructions, and keep the l14 suite passing as you go.

## The task

1. **Debug mode.** A `-debug` flag (listed by `web -help`), off by default. When a request
   fails with a server error:
   - with `-debug`: the `500` response shows the underlying error's own text (for a
     database failure, MySQL's message, unwrapped or wrapped but not replaced) and a Go
     stack trace;
   - without it: the generic `500` from l03, no error text, no stack trace.
2. **A JSON view of a note.** `GET /api/notes/{id}`:
   - a live note: `200`, `Content-Type: application/json`, a JSON object with `id` (a
     number), `title`, `body`, `created` and `expires` (RFC 3339 timestamps);
   - a missing, expired or malformed id: `404`, `application/json`, an object with an
     `"error"` field;
   - no session cookie is set.
3. **An account page.** `GET /account`, login required: shows the user's name, email and
   when the account was created (a date that includes the four-digit year), with
   `Cache-Control: no-store`. Anonymous: `303` to
   `/user/login`.
4. **Back to where they were going.** An anonymous user sent to login from a protected page
   lands on that page after logging in (`/account` → login → `303` to `/account`). No open
   redirect: the destination is always a path on this site.
5. **Change password.** `GET /account/password` shows a form with fields
   `current_password`, `new_password` and `confirm_password` (and the CSRF token).
   `POST /account/password`:
   - wrong current password, a new password under 8 characters, or a confirmation that
     doesn't match: `422` and the form again;
   - otherwise: the password is changed, `303` to `/account`, with a flash message.
   Afterwards, the old password no longer logs in and the new one does.

The grader causes the server error for item 1 by briefly renaming the `notes` table, so
`GET /` must read notes from the database (it has since l06).

Keep `go test ./...` from l14 green: fakes will need the new model methods.

## Setup

```bash
./setup.sh        # starter to work/, database at stage "test", TLS certificate in work/assets/tls/
cd work
go run ./cmd/web -dsn "$(../../../lib-notebin/db dsn)" -debug
```

## Done when

```bash
./verify.sh       # from challenge/
```

It runs the app with and without `-debug` against a hidden table, calls the API, signs up a
throwaway user (deleted afterwards) and walks through the account, login-redirect and
password flows.

And `go test -race ./...` in `work/` still passes.

## Rules

- **No AI assistance.** Package docs, the OWASP cheat sheets and the tutorial are your
  references.
- Don't edit `verify.sh`, `starter/` or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes the lab database container; work/ is kept
```
