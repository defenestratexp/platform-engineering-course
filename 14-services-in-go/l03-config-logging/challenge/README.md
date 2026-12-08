# l03 challenge: configurable, observable, and quiet about its errors

**Type:** build to a contract. **Time:** about 1.5 hours. **Needs:** Go 1.25+, curl.

notebin listens on a hard-coded port, logs with whatever it was using, and handles errors
wherever they happen. Make it configurable, give it structured logs, and give errors one
place to go.

## The task

`./setup.sh` copies the app as it stands after l02 into `work/`. Change it so that:

- A command-line flag **`-addr`** sets the listen address, default `:4000`. `web -help`
  lists it.
- The app logs with **`log/slog`** to stdout in a structured format (text or JSON handler,
  your choice). At start-up it logs one **INFO** line that includes the listen address.
- Shared dependencies (the logger now; more later) live in one struct, and the handlers are
  methods on it. All routes are registered in one function that returns the handler.
- Every server-side failure goes through one helper: it logs the underlying error at
  **ERROR** together with the request method and URI, and sends the client a generic `500`
  whose body gives nothing away (no error text, no file names, no stack trace).
- The app still **starts** when its templates are missing. Requests that need them get that
  clean `500`.

`verify.sh` builds the app, checks `-help`, runs it with `-addr` on a spare port and looks
for the INFO line, then runs it again from an **empty directory**, where the templates
can't be found, and expects a bare `500` for `GET /` and a structured ERROR line naming the
request and the underlying error. The l02 behaviour (pages, static files) still has to work
when run from `work/`.

Standard library only.

## Setup

```bash
./setup.sh
cd work
go run ./cmd/web -addr=:4000
```

## Done when

```bash
cd ..
./verify.sh       # exit 0 = PASS
```

And you can explain why the error detail belongs in the log and not in the response.

## Rules

- **No AI assistance.** `go doc flag`, `go doc log/slog` and the tutorial are your
  references.
- Don't edit `verify.sh` or `starter/`. Work only in `work/`.
- Keep `MY-NOTES.md`.
