# l15 Growing a service: debug mode, a JSON endpoint and account pages

By the end you can add features to an existing Go service without breaking it: a debug switch
that is safe by default, a small JSON API next to the HTML pages, an account page and a
password change that re-checks the old password, and a "take me back where I was" login
redirect that can't be turned into an open redirect.

## Why it matters on a platform team

Most work on a real service is extending it, not starting it. Each of these features is a
small, common pattern with one sharp edge: a debug flag that leaks stack traces in
production, an API that sets cookies or returns HTML errors to a JSON client, a password
change that doesn't ask for the current password, a `?next=` parameter that phishing kits
love. They are also the features reviewers look at first. And the l14 suite earns its keep
here: change an interface and the fakes tell you what you forgot.

## Concepts

### A debug switch that is off by default

In development you want the real error and where it happened in the browser; in production
the client must see a generic message (l03). Make that a flag that defaults to off:

```go
verbose := flag.Bool("verbose-errors", false, "show error details to clients (development only)")
```

and let the one central error helper decide what to write. `runtime/debug.Stack()` returns
the calling goroutine's stack as text:

```go
if app.verboseErrors {
	http.Error(w, fmt.Sprintf("%v\n\n%s", err, debug.Stack()), http.StatusInternalServerError)
	return
}
http.Error(w, http.StatusText(http.StatusInternalServerError), http.StatusInternalServerError)
```

Because every handler already goes through the helper, the feature is one `if`. The log
line is the same in both modes; only what the client sees changes. "Off by default" matters:
a deployment that forgets the flag must fail safe. Keep it out of the Kubernetes manifests
(l18) entirely.

To check it by hand you need a real server error. Anything that makes a query fail will do;
temporarily renaming a table in the lab database is the quickest.

### A JSON endpoint beside HTML pages

An API endpoint has different rules from a page:

- **Content type.** `Content-Type: application/json`, set before the status is written.
- **Errors are JSON too.** A client that parses JSON can't use an HTML 404 page. Return an
  object such as `{"error": "not found"}` with the right status.
- **No session.** It doesn't need a cookie, so it shouldn't load or save a session, and
  shouldn't go through the CSRF check (a `GET` doesn't anyway). Register it outside the page
  middleware.
- **A stable wire format.** Marshal a struct made for the API, with `json:"..."` tags,
  rather than the model struct. Then renaming a model field doesn't silently change the API.
- **Times as RFC 3339.** `encoding/json` writes a `time.Time` as RFC 3339
  (`2026-05-04T07:08:00Z`), which every language can parse. Convert to UTC first so clients
  all see the same zone.
- **Encode before writing.** `json.Marshal` into a byte slice, then write the header,
  status and body. If you stream with `json.NewEncoder(w).Encode(v)` and encoding fails
  halfway, you've already sent `200`.

```go
type itemOut struct {
	ID    int       `json:"id"`
	Name  string    `json:"name"`
	Added time.Time `json:"added"`
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	b, err := json.Marshal(v)
	if err != nil {
		http.Error(w, "encoding failed", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	w.Write(b)
}
```

This is the first step towards the REST lessons that follow in this module: resources,
status codes, and a format that's a contract.

### Pages for the logged-in user

An account page reads "who is this?" from the session's user ID and fetches the row. Two
points:

- Never select the password hash into a struct you pass to a template. Select only the
  columns the page shows.
- The page is personal: behind the login middleware, so it gets `Cache-Control: no-store`
  from l11 for free.

### Changing a password

A password change is a privileged action. Require the **current** password even though the
user is logged in: a session can be stolen, or a laptop left unlocked, and neither should be
enough to lock the owner out. Then:

1. validate the new password with the same rules as signup (length in characters, and at
   most 72 bytes for bcrypt), plus "the confirmation matches";
2. check the current password with bcrypt against the stored hash;
3. hash the new one with the same cost and update the row;
4. on success, redirect with a flash. On failure, `422` and the form again, never with the
   passwords filled back in.

A real system would also end the user's *other* sessions at this point (their old token may
be the stolen one). With a session store you can find by user, that's one `DELETE`; it's a
good stretch goal to think through.

### Return to the page they wanted, without an open redirect

When an anonymous user asks for a protected page, the login middleware sends them to the
login form. After a successful login they should land on the page they asked for, not a
fixed one.

Two places could remember it:

- **a query parameter**, `/user/login?next=/account`. Anyone can build that link, including
  `?next=https://evil.example/login`, and a careless implementation sends a freshly
  logged-in user to a phishing page. That's an **open redirect**.
- **the session**, written by the server at the moment it redirects to login. Only your own
  code writes it, and only with the path of a request your server actually received.

Even so, check the value before redirecting to it: it must be a path on this site. A string
starting with `/` is a path, except that browsers treat `//evil.example/x` (and
`/\evil.example/x`) as "another host, same scheme". Only remember `GET` requests: sending
someone back to a `POST` URL with a `GET` makes no sense. Read and delete the value in one
step so it's used once.

### Extending through interfaces

Adding `ByID` or a password-change method to the users model means adding it to the
interface the handlers use (l14). Every fake in the tests then fails to compile with
`fakeUsers does not implement userStore (missing method ...)`. That's the point: the
compiler hands you the list of tests to update.

## Try it

A scratch handler to see what `encoding/json` does with times and how a missing
`Content-Type` looks:

```go
package main

import (
	"encoding/json"
	"log"
	"net/http"
	"time"
)

type event struct {
	Name string    `json:"name"`
	At   time.Time `json:"at"`
}

func main() {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /event", func(w http.ResponseWriter, r *http.Request) {
		local := time.Date(2026, 5, 4, 9, 0, 0, 0, time.FixedZone("CEST", 2*60*60))
		json.NewEncoder(w).Encode(event{"deploy", local})   // no Content-Type set
	})
	log.Fatal(http.ListenAndServe("localhost:8080", mux))
}
```

```bash
curl -i localhost:8080/event
```

Note the content type net/http sniffed (`text/plain`), and the offset in the time. Fix
both: set the header, and convert with `.UTC()`.

Then, in the challenge app, ask for `/account` anonymously and see where you're sent:
`curl -sk -o /dev/null -w '%{http_code} %{redirect_url}\n' https://localhost:4000/account`.
Log in through a browser after visiting `/account` and check where the login lands you,
before and after your change.

## Common mistakes

- **The debug flag shows nothing.** The handler wrote its own `http.Error` instead of going
  through the central helper, so the helper's `if` never runs.
- **`http: superfluous response.WriteHeader call`** in the API handler: status written, then
  `http.Error` called on an encoding error. Marshal first.
- **The API sets a session cookie.** It's wrapped in the session middleware; mount it
  outside.
- **`Content-Type: text/plain; charset=utf-8`** on the JSON: the header was set after the
  first write, or not at all.
- **`fakeUsers does not implement userStore (missing method ByID)`** after adding a model
  method. Add it to the fake.
- **Login always goes to the same page.** The return path was stored after the redirect was
  written, or stored only for `POST`s, or read with a getter that doesn't delete it so it's
  stuck forever.
- **A wrong current password returns 500.** `bcrypt.ErrMismatchedHashAndPassword` wasn't
  turned into a model-level "bad credentials" error the handler can recognise.

## Check yourself

1. Why must the debug flag default to off, and why does the log line stay the same in both
   modes?
2. Why marshal JSON into a byte slice before writing the status, rather than encoding
   straight into the `ResponseWriter`?
3. Why should the JSON endpoint not load the session?
4. Why ask for the current password when the user is already logged in?
5. A colleague proposes `/user/login?next=<url>` for the return-after-login feature. What's
   the attack, and what does storing the path in the session plus a path check prevent?
6. Which values of a "return to" string would you refuse, even when it came from your own
   session?

<details>
<summary>Answers</summary>

1. A deployment that forgets the flag must not leak errors and stack traces to the public.
   Operators need the same information either way; only the client's view changes.
2. If encoding fails after the status is sent, the client already has a `200` and half a
   body; you can't change it to `500`. Encoding first lets you choose the status knowing the
   outcome.
3. It doesn't use one: loading costs a database query per request, saving may set a cookie
   on an API response, and it would put the endpoint behind CSRF and session rules meant for
   browser pages.
4. A logged-in session isn't proof the owner is present: it may be stolen or an unattended
   browser. Requiring the current password stops either from taking over the account.
5. An open redirect: an attacker sends a real login link that, after a genuine login,
   bounces the user to a look-alike site. With the path stored server-side, only paths of
   requests your server received can be stored, and the check refuses anything that isn't
   a local path.
6. Anything that isn't a path on this site: an empty string, absolute URLs
   (`https://...`), and scheme-relative ones like `//host/x` or `/\host/x`, which browsers
   treat as another host.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 16 offers further practice extending the app; the features
  here are this course's own.
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 7 (interfaces and implicit satisfaction), ch. 13
  (`encoding/json`, struct tags).
- [encoding/json](https://pkg.go.dev/encoding/json), [runtime/debug](https://pkg.go.dev/runtime/debug),
  [`http.Redirect`](https://pkg.go.dev/net/http#Redirect).
- OWASP cheat sheets:
  [Unvalidated Redirects and Forwards](https://cheatsheetseries.owasp.org/cheatsheets/Unvalidated_Redirects_and_Forwards_Cheat_Sheet.html),
  [Authentication (changing passwords)](https://cheatsheetseries.owasp.org/cheatsheets/Authentication_Cheat_Sheet.html),
  [Error Handling](https://cheatsheetseries.owasp.org/cheatsheets/Error_Handling_Cheat_Sheet.html).
- [RFC 3339: Date and Time on the Internet](https://www.rfc-editor.org/rfc/rfc3339).
