# l11 Accounts: password hashing, login sessions, authorization and CSRF

By the end you can store passwords so a stolen database doesn't give them away, log a user in
and out with server-side sessions without opening a session-fixation hole, keep anonymous
users out of pages that change data, and stop another website from submitting your forms on
your users' behalf.

## Why it matters on a platform team

Platform teams rarely write a login page from scratch, but they run, review and debug the
things that sit around one: internal dashboards, admin consoles, the identity proxy in front
of a tool, a webhook receiver that must only accept requests from one sender. The failure
modes are the same everywhere: a password table someone dumped, a cookie that was valid
before login and still valid after it, a state-changing `GET`, a form that any page on the
internet can post to. Being able to say which control stops which attack, and what each one
misses, is a standard interview and design-review question.

## Concepts

### Storing passwords: slow, salted, one-way

Never store a password, and never store a fast hash of it either. A database leak is the
realistic threat, and a fast hash (SHA-256, MD5) lets an attacker with a GPU test billions of
guesses per second against every row. What you want is a **password hashing function**:

- **one-way:** you can check a guess, but you can't turn the hash back into the password;
- **salted:** a random value is mixed into every hash, so two users with the same password
  get different hashes and precomputed tables are useless;
- **deliberately slow and tunable:** a **cost** (work factor) makes each guess expensive,
  and you raise it as hardware gets faster.

bcrypt, scrypt and Argon2id are the usual choices. Go's `golang.org/x/crypto/bcrypt` is
small and dependency-free:

```go
hash, err := bcrypt.GenerateFromPassword([]byte(pw), 12)  // cost 12
// hash looks like: $2a$12$Kq0vM.../...   (60 bytes)

err = bcrypt.CompareHashAndPassword(hash, []byte(guess))
// nil means it matched; bcrypt.ErrMismatchedHashAndPassword means it didn't
```

The output is self-describing: `$2a$` is the algorithm version, `12` is the cost, then 22
characters of salt and 31 of hash. That's why a `CHAR(60)` column holds it, why you never
need a separate salt column, and why you can raise the cost later: old hashes still verify
with the cost written inside them. Each +1 on the cost doubles the time; 12 takes a few
hundred milliseconds on a laptop, which a person logging in won't notice and an attacker
with a million guesses will.

Two bcrypt details to know:

- It only reads the **first 72 bytes** of the password. Current versions of the Go package
  return `bcrypt.ErrPasswordTooLong` rather than silently truncating; validate the length
  (in bytes, not characters) before hashing so the user gets a form error, not a 500.
- `CompareHashAndPassword` already runs in constant time with respect to the guess. Don't
  write your own comparison.

### Unique emails: let the database decide

The tempting way to reject a duplicate signup is to `SELECT` the email first and `INSERT`
only if nothing came back. Two signups for the same address at the same moment both see
"nothing" and both insert. The reliable way is a `UNIQUE` index on the column, an
unconditional `INSERT`, and a check of the error that comes back. MySQL reports a duplicate
key as error number **1062**. The driver returns a `*mysql.MySQLError`, and `errors.As`
finds it even if something wrapped it:

```go
var myErr *mysql.MySQLError
if errors.As(err, &myErr) && myErr.Number == 1062 {
	return ErrAlreadyRegistered   // a model-level error the handler understands
}
```

The handler then turns that into a field error and a `422`, the same way it treats any
other invalid input.

### One message for every failed login

If the login form says "no account with that email" for one failure and "wrong password"
for another, it has become an oracle: anyone can feed it a list of addresses and learn which
ones have accounts. Answer both cases with the same text and the same status. (Timing can
leak the same fact, since a missing user skips the slow bcrypt check; for a high-value
system you would hash against a dummy value in that case too.)

### Login is a privilege change: renew the session token

A session is a random token in a cookie that maps to data on the server (l09). Suppose an
attacker can get their own token into a victim's browser before the victim logs in: a
subdomain that sets cookies for the parent domain, a link on a site that accepts session IDs
in URLs, a shared kiosk. If the server keeps the same token through login, the attacker's
copy of the token is now logged in as the victim. That's **session fixation**.

The fix is one call at every change of privilege, login and logout both: issue a new token
for the same session data and throw the old one away. With scs that is
`sessions.RenewToken(ctx)`. After it, the cookie value is different, and the old token
points at nothing.

What goes *in* the session at login is just an identifier (the user's ID). Everything else
about the user is looked up when needed, so that deleting or changing the account takes
effect without waiting for sessions to expire (l12 builds on this).

### Authentication vs authorization

**Authentication** answers "who are you?" (the login). **Authorization** answers "may you
do this?" For notebin the rule is simple: anyone may read a note, only a logged-in user may
create one. The natural place for that rule is middleware around the protected routes, not
an `if` at the top of each handler, so a new protected route can't forget it:

```go
func onlyMembers(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !signedIn(r) {
			http.Redirect(w, r, "/signin", http.StatusSeeOther)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}
```

The `Cache-Control: no-store` header matters on shared machines and behind proxies: a page
built for one logged-in user must not be stored and shown to the next person who presses
Back.

Logout changes state, so it is a `POST` from a form with a button, never a link. A `GET`
that logs you out can be triggered by an `<img src>` on any page.

### CSRF: someone else's page submitting your form

The browser attaches your cookies to a request for your site no matter which page started
it. So a page on `evil.example` can contain

```html
<form action="https://notes.example/note/create" method="POST">...</form>
<script>document.forms[0].submit()</script>
```

and the request arrives with the victim's session cookie. That is **cross-site request
forgery**. The attacker can't read your response, but they don't need to; the damage is the
state change. Defences stack, and each closes a different gap:

| Layer | How it works | What it misses |
|---|---|---|
| `SameSite=Lax` cookies (scs's default) | the browser leaves the cookie off cross-site `POST`s | requests from *same-site* but different-origin pages (a sibling subdomain), and old browsers |
| Fetch metadata / origin checks | modern browsers send `Sec-Fetch-Site` and `Origin`; reject a `POST` that says `cross-site`. Go 1.25 packages this as `http.CrossOriginProtection` | clients that send neither header (it lets them through, because non-browser clients can't be forged by a web page anyway) |
| A synchronizer token | the server puts a random value in every form and in the session; a state-changing request must bring back the same value | nothing a page on another origin can do: it can't read your HTML to learn the token |

The token pattern is the one that works everywhere. Its shape:

1. When rendering any page with a form, make sure the session holds a random token (32 bytes
   from `crypto/rand`, base64-encoded) and put it in a hidden field.
2. Before any handler for `POST`, `PUT`, `PATCH` or `DELETE` runs, compare the submitted
   field with the session's value using `crypto/subtle.ConstantTimeCompare`. Missing or
   different: `400`, and the handler never runs.

Because it reads the session, the check has to run after the session middleware has loaded
it. And because it reads the form, it must parse the body, which means the body size limit
has to apply there too.

```go
ok := subtle.ConstantTimeCompare([]byte(fromSession), []byte(fromForm)) == 1
```

`http.CrossOriginProtection` (new in Go 1.25) is a one-line extra layer worth having:

```go
cop := http.NewCrossOriginProtection()
handler = cop.Handler(handler)   // rejects cross-origin unsafe requests with 403
```

## Try it

A scratch program that shows the cost of bcrypt and what a hash contains:

```go
package main

import (
	"fmt"
	"time"

	"golang.org/x/crypto/bcrypt"
)

func main() {
	for cost := 10; cost <= 14; cost++ {
		start := time.Now()
		h, _ := bcrypt.GenerateFromPassword([]byte("tea and biscuits"), cost)
		fmt.Printf("cost %d  %-8v  %s\n", cost, time.Since(start).Round(time.Millisecond), h)
	}
}
```

Run it inside the challenge's `work/` (the package is vendored there) as
`go run ./scratch` after putting the file in `work/scratch/main.go`, then delete the
directory. Run it twice: the hashes differ every time, because the salt is random.

With the challenge app running (`go run ./cmd/web -dsn "$(../../../lib-notebin/db dsn)"` from
`work/`), watch the session cookie change at login:

```bash
jar=$(mktemp)
curl -sk -c "$jar" -b "$jar" https://localhost:4000/user/login >/dev/null
grep -v '^#' "$jar"                       # note the session cookie value
# ... log in through the browser or with curl, then compare
```

And look at a stored hash (from `challenge/`): `../../lib-notebin/db root -e "SELECT email, hashed_password FROM notebin.users"`.

## Common mistakes

- **`bcrypt: password length exceeds 72 bytes`** from `GenerateFromPassword`, turned into a
  500. Validate the byte length in the form first.
- **`Error 1062 (23000): Duplicate entry 'a@example.com' for key 'users.uq_users_email'`**
  showing up as a 500. The duplicate wasn't recognised: compare the error *number* with
  `errors.As`, not the message text.
- **The cookie doesn't change at login.** The token wasn't renewed, or it was renewed
  before a redirect that never reached the client because the handler wrote the response
  first. Renew, put the user ID, then redirect.
- **Every POST gets 400 after adding the CSRF check**, including the login form. The
  hidden field is missing from one template, or it's inside a `{{with}}` block where `.`
  is no longer the page data, so `{{.CSRFToken}}` is empty.
- **The CSRF check runs before the session is loaded**, so the session's token always looks
  empty. Order the middleware: session, then CSRF check.
- **Logout via a link.** `GET /user/logout` must not do anything; the method-aware mux will
  answer it with 405 if you only register `POST`.

## Check yourself

1. Why is a `CHAR(60)` column enough for a bcrypt hash, salt included?
2. Two people sign up with the same email in the same millisecond. Which design rejects one
   of them reliably: SELECT-then-INSERT, or a unique index and checking the error? Why?
3. What does renewing the session token at login prevent? Describe the attack.
4. A page on another site posts a form to `/note/create`. Which of `SameSite=Lax`,
   `Sec-Fetch-Site` checking and a synchronizer token each stop it, and when does each one
   fail?
5. Why should the "wrong password" and "unknown email" responses be identical?
6. Why send `Cache-Control: no-store` on the create page but not on a public note?

<details>
<summary>Answers</summary>

1. The hash string carries the algorithm version, the cost and the 22-character salt
   alongside the 31-character digest, 60 bytes in all.
2. The unique index. SELECT-then-INSERT is a check-then-act race: both requests can pass the
   check before either inserts. The index makes the database the single place the decision
   is made, atomically.
3. Session fixation: an attacker plants a token they know in the victim's browser, waits for
   the victim to log in, then uses the same token as the victim. A new token at login makes
   the planted one worthless.
4. SameSite=Lax stops it in modern browsers when the other site is cross-site, but not from
   a same-site sibling origin. Sec-Fetch-Site/Origin checks stop browser requests from other
   origins, but pass requests that carry neither header. The token stops any request that
   can't read your page to learn the token, which no other origin can.
5. Different answers let anyone learn which emails have accounts (account enumeration),
   which feeds phishing and password-guessing.
6. The create page is personal to a logged-in user; a shared or proxied cache could show it
   to someone else. A public note is the same for everyone.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 10 (user authentication: routes, a users model, signup and
  password hashing, login, logout, authorization, CSRF).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 9 (errors, `errors.As`).
- [golang.org/x/crypto/bcrypt](https://pkg.go.dev/golang.org/x/crypto/bcrypt),
  [crypto/subtle](https://pkg.go.dev/crypto/subtle),
  [net/http `CrossOriginProtection`](https://pkg.go.dev/net/http#CrossOriginProtection).
- OWASP cheat sheets: [Password Storage](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html),
  [Session Management](https://cheatsheetseries.owasp.org/cheatsheets/Session_Management_Cheat_Sheet.html),
  [Cross-Site Request Forgery Prevention](https://cheatsheetseries.owasp.org/cheatsheets/Cross-Site_Request_Forgery_Prevention_Cheat_Sheet.html),
  [Authentication](https://cheatsheetseries.owasp.org/cheatsheets/Authentication_Cheat_Sheet.html).
- MDN: [Sec-Fetch-Site](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Sec-Fetch-Site),
  [SameSite cookies](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Set-Cookie#samesitesamesite-value).
- [MySQL server error 1062 (ER_DUP_ENTRY)](https://dev.mysql.com/doc/mysql-errors/8.4/en/server-error-reference.html).
