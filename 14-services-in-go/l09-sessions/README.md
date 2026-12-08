# l09 Sessions in MySQL and flash messages

By the end you can explain what a session is and where its data lives, add server-side
sessions backed by MySQL with the `scs` session manager, decide which routes load a session
and which don't, and use the session for a one-time "flash" message that survives a
redirect and a restart of the app.

## Why it matters on a platform team

HTTP is stateless: each request arrives on its own. Anything that must persist between
requests (who is logged in, a CSRF token, a message for the next page) needs a session, and
where that session lives decides how the service scales. A session kept in process memory
works on a laptop and breaks the day there are two replicas behind a load balancer, or the
day a rolling deploy restarts every pod and logs everyone out. Platform reviews ask "is
this service stateless?" for exactly this reason.

## Concepts

### Cookie, token, store

A server-side session has three parts:

1. **A store** holding the session data: a table row, a Redis key, a map in memory.
2. **A token**, a long random string that is the key into the store.
3. **A cookie** in the browser holding only the token.

On each request the session middleware reads the cookie, loads the data for that token from
the store, lets the handler read and change it, and after the handler finishes, saves it
back and (if needed) sends the cookie.

The alternative is a **client-side session**: all the data inside the cookie, signed (and
perhaps encrypted) so the client can't tamper with it. That needs no store, but the cookie
grows with the data, and you can't revoke a single session before it expires because the
server keeps no record of it. With a server-side store, deleting the row ends the session.

### What an attacker gets

- **Steals the cookie:** they can act as that user until the session expires or is
  destroyed. That's why the cookie must be `HttpOnly` (scripts can't read it), `Secure`
  once the site is HTTPS (l10), and `SameSite` (l11).
- **Reads a row of the store:** they get the token and the data. The token is as good as
  the cookie. Treat the session table as sensitive, and never put secrets in session data
  that you wouldn't want an attacker with database read access to see.

### Why a shared store

With the session in MySQL, every replica of the app reads the same session, so a load
balancer can send consecutive requests to different pods, and a restart loses nothing.
In-memory sessions force "sticky" load balancing and still lose everything on a deploy.

The cost is a database round trip on every request that loads a session. That is why
session middleware belongs on **dynamic pages only**: a stylesheet or image doesn't need
the user's session, and wrapping the static file server would add a query (and possibly a
`Set-Cookie`) to every asset request.

### scs in one page

`github.com/alexedwards/scs/v2` is a small session manager; `scs/mysqlstore` is its MySQL
store. The moving parts:

```go
sm := scs.New()                       // defaults: in-memory store, 24h lifetime
sm.Store = mysqlstore.New(db)         // a *sql.DB; starts a cleanup goroutine for expired rows
sm.Lifetime = 3 * time.Hour           // absolute lifetime of a session
sm.IdleTimeout = 30 * time.Minute     // optional: end idle sessions sooner
```

- `sm.LoadAndSave(next)` is the middleware. Requests that pass through it can use the
  session; a handler outside it that touches the session panics with "no session data in
  context".
- Inside a handler: `sm.Put(ctx, key, value)`, `sm.GetString(ctx, key)`,
  `sm.GetInt(...)`, `sm.Exists(...)`, `sm.Remove(...)`, all keyed by the request context
  (`r.Context()`).
- `sm.PopString(ctx, key)` returns the value **and deletes it** in one step.
- A cookie is only sent when the session was modified, so a visitor who never triggers a
  `Put` never gets one.
- The default cookie is `HttpOnly` and `SameSite=Lax`. `sm.Cookie.Secure` and friends
  change it.

The MySQL store expects a table of a fixed shape (documented in the `mysqlstore` README):
a 43-character token as the primary key, a `BLOB` of data and a `TIMESTAMP(6)` expiry with
an index on it. The data blob is gob-encoded, so values you `Put` must be types `gob` can
encode; plain strings, numbers and bools are fine.

### Who creates the table

In l04 the app's `web` account got row privileges only: it can't `CREATE TABLE`. That was
deliberate, and it means a new table needs someone with more rights. In a real system this
is a **migration**: a versioned SQL file in the repository, applied by a deploy step or a
migration tool that runs with a privileged account, before the new app version starts.
Here, write the migration as a file in `work/db/` and apply it as root.

### Flash messages

A flash is a message for the **next** page the user sees: "Saved.", "You have logged
out.". The pattern:

1. The handler that does the work puts the message in the session, then redirects (`303`).
2. Whatever renders the next page pops the message (read and delete) and shows it.

Because the message is popped, a reload shows nothing. Because it lives in the session
store, it survives even if the request that shows it is served by a different replica, or
by the same app after a restart. Popping in one central place (the function that builds
your template data) means every page can show a flash without each handler remembering to.

## Try it

Look at a session from both ends. With any app that uses scs and the MySQL store running:

```bash
curl -si -c jar localhost:4000/some-page-that-puts | grep -i set-cookie
#   set-cookie: session=Gk2...; Path=/; Expires=...; HttpOnly; SameSite=Lax
../../lib-notebin/db root -e 'SELECT token, expiry, LENGTH(data) FROM notebin.sessions'
```

The cookie value equals a `token` in the table, and the data is opaque bytes. Then:

- Delete that row and repeat a request with the same cookie jar: the session is gone.
- Request a static file with `curl -si` and confirm there is no `Set-Cookie`.

A scratch experiment with the in-memory store shows the restart problem directly:

```go
sm := scs.New() // in-memory
mux.HandleFunc("GET /set", func(w http.ResponseWriter, r *http.Request) {
	sm.Put(r.Context(), "n", 42)
})
mux.HandleFunc("GET /get", func(w http.ResponseWriter, r *http.Request) {
	fmt.Fprintln(w, sm.GetInt(r.Context(), "n"))
})
http.ListenAndServe("localhost:8080", sm.LoadAndSave(mux))
```

`curl -c j localhost:8080/set; curl -b j localhost:8080/get` prints 42. Restart the program
and `get` again: 0.

## Common mistakes

- **`panic: scs: no session data in context`.** A handler that uses the session isn't
  wrapped by `LoadAndSave`.
- **`Error 1146 (42S02): Table 'notebin.sessions' doesn't exist`** in the log on the first
  `Put`. The migration wasn't applied.
- **`Error 1142 (42000): CREATE command denied to user 'web'`.** You tried to create the
  table with the app's account. Use an admin account.
- **The flash shows twice**, or never. Read it with `Get` instead of `Pop`, or popped it in
  the handler that set it.
- **Static files set cookies.** The session middleware wraps the whole mux.
- **`gob: type not registered for interface`** when saving. A custom type was stored in the
  session without `gob.Register`.

## Check yourself

1. What exactly is in the session cookie, and what is in the `sessions` table?
2. Why does a MySQL-backed session survive an app restart when an in-memory one doesn't?
3. Why shouldn't the static file server run inside `LoadAndSave`?
4. What makes a flash message appear exactly once?
5. You run three replicas of an app with in-memory sessions behind a round-robin load
   balancer. What do users see?
6. Why can't the `web` user create the sessions table, and is that a problem?

<details>
<summary>Answers</summary>

1. The cookie holds only a random token. The table holds the token, the encoded session
   data and the expiry time.
2. The data lives in the database, outside the process. A restarted process loads it again
   using the token in the browser's cookie.
3. It would cost a database read (and maybe a write) per asset request, and could send
   `Set-Cookie` headers on cacheable files, for data static files never use.
4. It is read and deleted in the same step (`Pop`), on the next page that renders.
5. Their session exists on one replica only, so roughly two requests in three look logged
   out, flashes vanish, and forms with session-bound tokens fail.
6. It was given row privileges only, so a compromised app can't change the schema. It's
   not a problem: schema changes are migrations, run separately with a privileged account.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 8 (choosing a session manager, setting it up, working with
  session data).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 14 (the context, which is how scs passes session
  data to handlers).
- [scs](https://github.com/alexedwards/scs) and its
  [mysqlstore README](https://github.com/alexedwards/scs/tree/master/mysqlstore) (the table
  schema).
- [OWASP Session Management Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Session_Management_Cheat_Sheet.html).
- MDN: [Using HTTP cookies](https://developer.mozilla.org/en-US/docs/Web/HTTP/Cookies),
  [Set-Cookie](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Set-Cookie).
