# l12 challenge: log out deleted accounts immediately

**Type:** build to a contract. **Time:** about 1 hour. **Needs:** Go 1.25+, Docker, curl.

notebin has accounts (l11). "Logged in" currently means "the session holds a user ID", so an
account deleted from the database keeps working until its session expires. Fix that with
request-scoped authentication.

## The task

- Middleware on the page routes that, when the session holds a user ID, checks that the
  account still exists in the database, and records "authenticated" in the **request
  context**.
- Your "is authenticated" helper reads the context, not the session. The nav bar and the
  protected-route middleware both use it.
- If the existence check fails with an error, that's a server error (500), not a silent
  logout.

The contract `verify.sh` checks:

| Step | Expected |
|---|---|
| sign up and log in a throwaway user | as in l11 |
| logged-in `GET /note/create` | `200` |
| logged-in `GET /` | the nav offers a logout button |
| the user's row is deleted from `users` behind the app's back | |
| the very next `GET /note/create` | `303` to `/user/login` |
| `GET /` | the nav no longer offers logout |

## Setup

```bash
./setup.sh        # starter to work/, database at stage "users", TLS certificate in work/assets/tls/
cd work
go run ./cmd/web -dsn "$(../../../lib-notebin/db dsn)"
```

## Done when

```bash
./verify.sh       # from challenge/
```

## Rules

- **No AI assistance.** `go doc context`, `go doc net/http.Request.WithContext` and the
  tutorial are your references.
- `go vet ./...` should be clean (it flags string context keys).
- Don't edit `verify.sh`, `starter/` or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes the lab database container; work/ is kept
```
