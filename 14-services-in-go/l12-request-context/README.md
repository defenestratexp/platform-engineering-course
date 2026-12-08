# l12 Request context: carrying per-request facts through the middleware chain

By the end you can attach a value to one request in middleware and read it in a handler
further down, choose a key type that can't collide with anyone else's, decide what belongs in
a request's context and what doesn't, and make "is this user still allowed in?" a decision
made once per request against the database instead of trusted from the session.

## Why it matters on a platform team

`context.Context` is everywhere in Go services and in the Kubernetes code you'll read:
cancellation, deadlines, request IDs, trace spans, the authenticated caller. Platform
middleware (auth proxies, tracing, tenancy, rate limiting) works by putting something into
the request's context so the code below can use it. Misusing context (stuffing the database
pool into it, using string keys that collide, forgetting that `WithValue` returns a *new*
request) produces bugs that are invisible until two libraries disagree.

## Concepts

### Two jobs of `context.Context`

A `context.Context` carries two kinds of thing down a call chain:

1. **Cancellation and deadlines.** `ctx.Done()` closes when the client disconnects, a
   timeout fires or someone calls `cancel()`. Database drivers, HTTP clients and anything
   else that takes a `ctx` stop work when it does. You met this in l05 with
   `context.WithTimeout` around queries.
2. **Request-scoped values.** A small number of facts about *this* request: who the caller
   is, a request ID, a trace span.

Every `*http.Request` carries one: `r.Context()`. net/http cancels it when the client goes
away or the handler returns.

Contexts are immutable. You never change one; you wrap it:

```go
ctx := context.WithValue(parent, key, value)   // parent is untouched
```

### Putting a value on a request

Requests are also treated as immutable once they're being served. To pass a value
downstream, middleware makes a shallow copy of the request with the new context and passes
*the copy* to the next handler:

```go
func tagRequest(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ctx := context.WithValue(r.Context(), traceKey{}, newTraceID())
		next.ServeHTTP(w, r.WithContext(ctx))   // the copy, not r
	})
}
```

Call `r.WithContext(ctx)` and then pass `r` along unchanged, and the value is lost: nothing
modified `r`.

### Keys: an unexported type, never a bare string

`WithValue` stores a key and a value; `Value(key)` walks up the chain comparing keys with
`==`. Two values are equal only if their **types** are equal too. So if every package
declares its own unexported key type, no other package can produce a key equal to yours,
even with the same spelling:

```go
type ctxKey int                    // unexported: only this package can make one

const (
	keyTraceID ctxKey = iota
	keyTenant
)
```

A plain string key (`"user"`) is shared with every other package that picked the same
string, and `go vet` warns about it ("should not use built-in type string as key for
value").

### Reading it back safely

`Value` returns `any`, and `nil` when the key isn't there. Use the comma-ok type assertion,
which never panics, and decide what a missing value means:

```go
func traceID(r *http.Request) string {
	id, ok := r.Context().Value(keyTraceID).(string)
	if !ok {
		return "unknown"
	}
	return id
}
```

Wrap the lookup in a small helper like this so handlers never touch the key or the
assertion. For an "is authenticated" flag the safe default for a missing or mistyped value
is obviously *false*.

### What belongs in a request's context

Rule of thumb: values that are **about this request** and would be meaningless for the
next one. Yes: the authenticated user's ID or a "verified" flag, a request ID, a deadline, a
trace span, the tenant the request is for. No: the database pool, the logger, configuration,
the template cache. Those are dependencies of the application; give them to handlers through
the application struct (l03), where the compiler checks they're there. A dependency hidden
in a context is a runtime `nil` waiting to happen.

### Re-checking the user on every request

After l11, "logged in" means "the session has a user ID". But the session lives for twelve
hours. If an administrator deletes or disables the account at 10:00, a session created at
09:00 keeps working until 21:00. The fix is to verify once per request, early:

1. Middleware (after the session is loaded) reads the user ID from the session.
2. If there is one, it asks the database whether that account still exists and is allowed
   in. A single-row existence check is cheap: `SELECT EXISTS(SELECT 1 FROM ... WHERE id = ?)`
   returns `0` or `1` and never "no rows".
3. Only if it does, the middleware records "authenticated" in the request's context.
4. Every later decision (the nav bar, the protected-route middleware, handlers) asks the
   context, not the session.

The database is asked once per request, and every part of the request sees the same
answer. If the check itself fails (database down), that's a server error, not a silent
"logged out".

## Try it

A scratch program showing the copy semantics and key isolation:

```go
package main

import (
	"context"
	"fmt"
	"net/http/httptest"
)

type key int

const keyColour key = 0

func main() {
	r := httptest.NewRequest("GET", "/", nil)

	r.WithContext(context.WithValue(r.Context(), keyColour, "blue"))   // result thrown away
	fmt.Println("after discarding the copy:", r.Context().Value(keyColour))

	r2 := r.WithContext(context.WithValue(r.Context(), keyColour, "blue"))
	fmt.Println("original:", r.Context().Value(keyColour), " copy:", r2.Context().Value(keyColour))

	fmt.Println("int 0 as key:", r2.Context().Value(0))   // same number, different type
}
```

Expect `<nil>`, then `<nil>` and `blue`, then `<nil>`: the untyped `0` becomes an `int`,
which is not a `key`.

In the challenge app, log in, then delete your own row from a second terminal (in
`challenge/`) and reload:

```bash
../../lib-notebin/db root -e "DELETE FROM notebin.users WHERE email='you@example.com'"
```

## Common mistakes

- **The value is always missing downstream.** `r.WithContext` was called but its result
  wasn't passed to `next.ServeHTTP`.
- **`go vet`: `should not use built-in type string as key for value; define your own type to
  avoid collisions`.** Use an unexported key type.
- **`panic: interface conversion: interface {} is nil, not bool`.** A one-value type
  assertion on a missing key. Use the comma-ok form.
- **The check runs before the session is loaded**, so it never sees a user ID. It must sit
  inside the session middleware.
- **Every request does three lookups.** The "is authenticated" helper still queries the
  database or session each time it's called. Do the work once in middleware; the helper
  only reads the context.

## Check yourself

1. Why does `r.WithContext(ctx)` return a new request instead of modifying `r`?
2. Two packages both use `context.WithValue(ctx, "user", ...)`. What goes wrong, and how
   does an unexported key type prevent it?
3. Should the `*sql.DB` pool be stored in the request context? Why or why not?
4. A user's account is deleted while they're logged in. Without the l12 middleware, how
   long can they keep creating notes?
5. What should the "is authenticated" helper return when the context has no value for the
   key, and why that default?

<details>
<summary>Answers</summary>

1. A request may be shared with code that's still running (other middleware, the server
   itself). Copy-on-change keeps every holder's view consistent; only the code that made
   the copy sees the new context.
2. They read and overwrite each other's values: the keys compare equal. Values of distinct
   types never compare equal, so a key of a type only one package can construct is unique.
3. No. It's an application dependency, the same for every request. Put it in the
   application struct, where a missing pool is a compile-time or start-up problem rather
   than a runtime `nil` from `Value`.
4. Until the session expires: up to its full lifetime (twelve hours in notebin).
5. False. A missing value means the middleware didn't vouch for the request, and the safe
   assumption is that it isn't authenticated.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 11 (request context, and using it for authentication).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 14 (the context: values, cancellation,
  timeouts).
- [context package](https://pkg.go.dev/context), especially the `WithValue` documentation on
  key types; [`http.Request.WithContext`](https://pkg.go.dev/net/http#Request.WithContext).
- Go blog: [Go Concurrency Patterns: Context](https://go.dev/blog/context),
  [Contexts and structs](https://go.dev/blog/context-and-structs).
