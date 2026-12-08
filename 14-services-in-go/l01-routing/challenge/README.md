# l01 challenge: start notebin

**Type:** build to a contract. **Time:** about 1.5 hours. **Needs:** Go 1.25+, curl.

Over this module you build **notebin**, a small site where people share plain-text notes that
expire after a day, a week or a year. It grows one lesson at a time into a real service: a
MySQL database, HTML templates, sessions, HTTPS, accounts, tests, a container image, a CI
pipeline and a Kubernetes deployment. This first step is the skeleton: a module, one
executable and a route table.

## The task

Create a Go module in `work/` with an executable in `work/cmd/web` that listens on
**`:4000`** (hard-coded for now; l03 adds a flag) and answers this contract:

| Request | Response |
|---|---|
| `GET /` | `200`, placeholder text for the home page |
| `GET /anything-else` | `404`. The home route matches `/` exactly; it is not a catch-all |
| `GET /note/view/{id}` | `200` and the body mentions the id, **only** when id is a positive integer (`7`, `42`). Anything else (`abc`, `0`, `-1`, `1.5`) is `404`, and so is `/note/view/7/extra` |
| `GET /note/create` | `200`, placeholder text for a form (exactly this path; `/note/create/` is not it) |
| `POST /note/create` | `201 Created`, placeholder text |
| any other method on those paths | `405` with an `Allow` header |
| `HEAD` of a `GET` route | the same status as the `GET` |

Use your own `ServeMux`, not the package-level default one. Standard library only.

## Setup

```bash
./setup.sh        # creates work/ (git-ignored); your module goes there
cd work
go mod init <your module path>
```

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # builds ./cmd/web in work/, runs it on :4000, checks the table
```

Port 4000 must be free while it runs. `verify.sh` exits `0` on PASS, `1` on FAIL, `2` if it
can't run (no Go, port busy).

And you can explain, without notes, why registering the home page on `"/"` would have served
every unknown path with a `200`.

## Rules

- **No AI assistance.** `go doc net/http.ServeMux`, the tutorial and the Go blog are your
  references.
- Type the code yourself. Reading books and docs is fine; pasting listings is a rep you
  didn't do.
- Don't edit `verify.sh` or anything outside `work/`.
- Keep `MY-NOTES.md`.

## How this module's challenges fit together

Each lesson's challenge starts from a **starter**: the app as it stands at the end of the
previous lesson, written by the course, copied into that lesson's `work/` by `./setup.sh`.
So you can start any lesson without finishing the ones before it, and if your l03 went
sideways, l04 still starts clean. Each `verify.sh` grades its own lesson only; later lessons
change some answers on purpose (the database turns unknown ids into 404s, logins turn
`/note/create` into a redirect).
