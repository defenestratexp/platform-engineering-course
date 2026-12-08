# l07 Middleware: security headers, request logs and panic recovery

By the end you can write HTTP middleware in plain Go, compose it in a deliberate order, set
the browser-hardening headers every response should carry, log one structured line per
request, and turn a panic in a handler into a logged `500` instead of a dropped connection.

## Why it matters on a platform team

Cross-cutting behaviour (headers, logging, auth, tracing, rate limits, panic handling) is
where platform teams put their standards. A shared middleware package is how a hundred
services get the same security headers and the same log format without a hundred copies of
the same code. When a service is missing a header in a security scan, or logs every request
twice, or one bad request takes the whole process down, the cause is almost always the
middleware chain: what is in it, and in which order.

## Concepts

### What a middleware is

A middleware is a function that takes the next `http.Handler` and returns a new one that
wraps it:

```go
func timing(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()        // runs on the way in
		next.ServeHTTP(w, r)       // everything further in runs here
		elapsed := time.Since(start) // runs on the way out
		_ = elapsed
	})
}
```

Code before `next.ServeHTTP` runs on the way in, code after it runs on the way out, and a
middleware that decides not to call `next` at all (a failed auth check, a rate limit)
short-circuits the request. Because the result is itself a `Handler`, middleware stacks:
`timing(gzip(mux))` is a handler whose outer layer is `timing`.

The signature `func(http.Handler) http.Handler` is a convention, not a type the standard
library defines. Sticking to it is what lets any middleware from any package compose with
any other.

### Order is behaviour

Wrapping is easiest to read inside out. For `a(b(c(handler)))` a request passes through
`a`, then `b`, then `c`, then the handler, and the response comes back out through `c`, `b`,
`a`. Some consequences:

- A layer can only observe or modify what happens **inside** it. A panic recoverer placed
  inside the logger can't catch a panic raised by the logger.
- A layer that writes a response and stops (a `403` from an auth check) prevents everything
  inside it from running, including any header-setting middleware further in. Put header
  setting outside anything that can short-circuit, or the short-circuited responses go out
  without the headers.
- Middleware wrapped around the **whole mux** sees every request, including ones the mux
  answers itself (`404`, `405`). Middleware wrapped around **one route's handler** only
  runs when that route matches.

A tiny helper makes a chain read in request order, outermost first:

```go
// stack(h, first, second) == first(second(h))
func stack(h http.Handler, layers ...func(http.Handler) http.Handler) http.Handler {
	for i := len(layers) - 1; i >= 0; i-- {
		h = layers[i](h)
	}
	return h
}
```

Libraries such as `justinas/alice` do the same thing; you don't need one.

### Security headers

Browsers enforce a number of protections only when the server asks for them:

| Header | What it tells the browser |
|---|---|
| `Content-Security-Policy: default-src 'self'` | load scripts, styles, images, fonts and frames only from this origin; inline `<script>` and `style="..."` are blocked unless allowed. The main defence against injected script |
| `Referrer-Policy: strict-origin-when-cross-origin` | send the full URL as `Referer` within the site, only the origin to other HTTPS sites, and nothing when going from HTTPS to HTTP |
| `X-Content-Type-Options: nosniff` | trust the `Content-Type`; never guess that a "text" file is really a script |
| `X-Frame-Options: deny` | don't render this page inside a frame on any site (clickjacking). The CSP equivalent is `frame-ancestors 'none'` |
| `X-XSS-Protection: 0` | turn off the old built-in "XSS auditor". It has been removed from modern browsers, and where it still exists it could be abused to suppress legitimate scripts; CSP replaces it |

Set them in the middleware **before** calling `next`. Once the handler writes the status
line, the headers are gone; a header set after `next.ServeHTTP` returns arrives too late
for any handler that wrote a body.

A strict CSP has a cost: no inline styles or scripts. If your templates use `style="..."`,
the browser blocks it and logs a CSP violation in the console. Move styling to the
stylesheet.

### Request logging

One line per request, structured, at INFO:

```go
logger.Info("request", "method", r.Method, "uri", r.URL.RequestURI(), "remote", r.RemoteAddr, "proto", r.Proto)
```

`r.URL.RequestURI()` gives the path plus query string, as the client sent it. If you also
want the status code and duration, you need to see what the handler wrote, which means
wrapping the `ResponseWriter` in your own type that records the status in `WriteHeader`.
That's a good exercise, but watch the trap: a wrapper that hides optional interfaces
(`http.Flusher`, `http.Hijacker`) breaks streaming and websockets. Go 1.20's
`http.ResponseController` and an `Unwrap() http.ResponseWriter` method on your wrapper are
the modern way to keep those working.

Log each request exactly once. Two logging layers (one around the mux, one around a route
group) is a common way to end up with duplicate lines and double-counted metrics.

### Panic recovery

`net/http` already recovers panics in handlers: it logs a stack trace through the server's
error log and **closes the connection** without writing a response. The client sees an empty
reply ("Empty reply from server" in curl, a network error in a browser). Your own recovery
middleware can do better: answer with a proper `500`, log through your structured logger,
and still close the connection.

```go
defer func() {
	if v := recover(); v != nil {
		w.Header().Set("Connection", "close")
		// log v, then send a generic 500
	}
}()
next.ServeHTTP(w, r)
```

`recover` only works in a deferred function on the **same goroutine** that panicked. A
panic in a goroutine your handler started is not caught by any middleware; it crashes the
entire process. Goroutines started from a handler need their own `defer`/`recover` if a
panic there must not take the server down.

Setting `Connection: close` asks net/http to close the TCP connection after this response.
After a panic you can't be sure what state the connection is in (half a body may have been
written), so not reusing it is the safe choice.

If the handler had already started writing before it panicked, your `500` can't replace the
`200` that is already on the wire. That is one more reason to render pages into a buffer
first (l06).

## Try it

A scratch program:

```go
package main

import (
	"log"
	"net/http"
)

func tag(name string) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			log.Printf("in  %s", name)
			next.ServeHTTP(w, r)
			log.Printf("out %s", name)
		})
	}
}

func main() {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /ok", func(w http.ResponseWriter, r *http.Request) { w.Write([]byte("ok\n")) })
	mux.HandleFunc("GET /boom", func(w http.ResponseWriter, r *http.Request) { panic("boom") })
	h := tag("outer")(tag("inner")(mux))
	log.Fatal(http.ListenAndServe("localhost:8080", h))
}
```

```bash
curl -i localhost:8080/ok      # log: in outer, in inner, out inner, out outer
curl -i localhost:8080/nope    # the 404 also passes through both layers
curl -i localhost:8080/boom    # curl: (52) Empty reply from server; a stack trace in the log
```

Notice that after `/boom` neither "out" line is printed: the panic unwound straight past
them. Now add a recovering middleware as the outermost layer and repeat: you should get a
`500` and a `Connection: close` header. Move it to be the innermost layer and confirm it
still catches the handler's panic but would not catch one raised in `tag`.

Check headers from the command line with `curl -sI localhost:8080/ok`.

## Common mistakes

- **Headers missing on 404s or static files.** The header middleware wraps individual
  routes instead of the whole mux, so responses the mux generates itself skip it.
- **Headers set after `next.ServeHTTP`.** Too late; the handler already sent them.
- **`http: superfluous response.WriteHeader call`** in the log after a panic. The handler
  wrote a status, then panicked, then your recovery tried to write `500`. Buffered rendering
  avoids the half-written response.
- **The process still dies.** The panic happened in a goroutine started by the handler.
- **Every request logged twice.** Two logging layers.
- **Browser console: "Refused to apply inline style because it violates the following
  Content Security Policy directive".** An inline `style` attribute under
  `default-src 'self'`.

## Check yourself

1. In `a(b(handler))`, which middleware's code runs first on the way in, and which runs
   first on the way out?
2. Why must the panic recoverer be the outermost layer?
3. What does a client see when a handler panics and no middleware recovers it?
4. A handler starts a goroutine that panics. What happens, and why can't middleware help?
5. Why set `X-XSS-Protection: 0` instead of `1; mode=block`?
6. A `405` from the mux arrives without your security headers. Where is the header
   middleware?

<details>
<summary>Answers</summary>

1. `a` runs first on the way in. On the way out `b`'s trailing code runs first, then `a`'s.
2. It can only catch panics from code it wraps. Anything outside it (including the logger
   or header middleware, if they were outer) would panic uncaught.
3. net/http recovers it, logs a stack trace, and closes the connection without a response,
   so the client gets an empty reply or a connection reset.
4. The whole program crashes. `recover` only stops a panic on the goroutine where the
   deferred call runs; the middleware's defer is on the request goroutine.
5. The auditor is gone from current browsers, and where it survived it had exploitable side
   effects. A Content-Security-Policy is the real protection; `0` explicitly disables the
   legacy filter.
6. Around individual routes (or inside the mux). It needs to wrap the mux itself to see
   responses the mux writes.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 6 (how middleware works, headers, request logging, panic
  recovery, composing chains).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 9 (`panic` and `recover`), ch. 13 (the server
  and middleware in the standard library chapter).
- MDN: [Content-Security-Policy](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Content-Security-Policy),
  [Referrer-Policy](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Referrer-Policy),
  [X-Content-Type-Options](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/X-Content-Type-Options),
  [X-Frame-Options](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/X-Frame-Options),
  [X-XSS-Protection](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/X-XSS-Protection).
- [OWASP HTTP Headers Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/HTTP_Headers_Cheat_Sheet.html).
- [net/http `ResponseController`](https://pkg.go.dev/net/http#ResponseController) and
  [`Server.ErrorLog`](https://pkg.go.dev/net/http#Server).
