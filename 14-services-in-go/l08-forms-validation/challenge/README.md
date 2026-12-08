# l08 challenge: the new-note form

**Type:** build to a contract. **Time:** about 2.5 hours. **Needs:** Go 1.25+, curl, Docker
(for the lab database).

The starter in `work/` is notebin at the end of l07. `GET /note/create` is still placeholder
text and `POST /note/create` inserts a fixed note. Replace both with a real form, validated
on the server.

## The task

**`GET /note/create`** renders an HTML page with a `<form>` that POSTs to `/note/create`
and has these fields (the names matter):

| Field | Input |
|---|---|
| `title` | text |
| `body` | textarea |
| `expires` | radio buttons with values `1`, `7` and `365` (days) |

**`POST /note/create`**:

| Request | Response |
|---|---|
| body that can't be parsed (for example bad percent-encoding, `title=%zz`) | `400` |
| any validation failure (rules below) | `422`, the form rendered again with a message for each bad field and the values the user typed put back |
| valid | insert the note, then `303 See Other` to `/note/view/<new id>` |

Validation rules:

- `title`: required (not blank), at most **100 characters**. Characters, not bytes: a title
  of 30 four-byte emoji plus a few words is valid.
- `body`: required (not blank).
- `expires`: must be `1`, `7` or `365`. Anything else (`3`, `seven`, missing) is a `422`.

A valid note expires that many days after it was created (the stored `expires` is
`created` plus N days), and its view page shows the body.

Put the reusable checks (not blank, max characters, one-of) in their own package, for
example `internal/validator`; l11 reuses them for signup and login.

Standard library only.

## Setup

```bash
./setup.sh        # copies the starter to work/, recreates the lab database (course-m14-mysql)
cd work
go run ./cmd/web -dsn "$(../../../lib-notebin/db dsn)"
```

`setup.sh` rebuilds the lab database (MySQL in a container on `127.0.0.1:33061`) with the
notes table, a few seed notes and the `web` account. From `challenge/`,
`../../lib-notebin/db dsn` prints the DSN and `../../lib-notebin/db web` opens a mysql client
as the app user, handy for checking what an insert stored. The MySQL driver is already in
`work/vendor`; Go uses it automatically.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh
```

It builds your app, runs it on a spare port, checks the form fields, sends a malformed body,
empty fields, a 101-character title, a long emoji title, bad `expires` values and a valid
note, and checks the stored expiry. Notes it creates are deleted afterwards.

And you can explain Post/Redirect/Get: what goes wrong without it.

## Rules

- **No AI assistance.** Use the tutorial and `go doc`.
- Don't edit `verify.sh`, `starter/`, or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes the lab database container; work/ is kept
```
