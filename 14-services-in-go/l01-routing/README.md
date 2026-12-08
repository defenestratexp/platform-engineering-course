# l01 A module, a server and a router

By the end you can start a Go web service from an empty directory: create the module, write
an executable that listens for HTTP, and route requests by method and path with the standard
library's `http.ServeMux`, including wildcards, exact matches and the automatic `405` that a
method-aware router gives you.

## Why it matters on a platform team

Most of the services a platform team runs or reviews are small HTTP servers: webhooks,
admission controllers, exporters, internal APIs, health endpoints. Since Go 1.22 the
standard library's router handles methods and path parameters, so many teams no longer pull
in a framework for it. You need to read a route table and know exactly which handler a
request reaches, and why a path you didn't expect is answering `200`.

## Concepts

### A module and an executable

A **module** is a tree of Go packages versioned together, described by `go.mod` at its root.
The first line names the **module path**, which is the prefix of every import path inside
it:

```bash
mkdir work && cd work
go mod init example.com/notebin
```

```
module example.com/notebin

go 1.25.0
```

The `go` line is the minimum language version the module needs. An executable is any
package named `main` with a `func main()`. By convention each executable lives in its own
directory under `cmd/`, so `cmd/web/main.go` builds a binary called `web`:

```bash
go run ./cmd/web            # compile to a temp dir and run
go build -o web ./cmd/web   # or build a binary you keep
```

The module path doesn't have to be a real URL until someone needs to `go get` it. Pick one
you would be happy to see in an import line; `example.com/...` is reserved for examples and
never resolves.

### Handlers: one interface, one method

Everything that answers HTTP in Go satisfies one interface:

```go
type Handler interface {
	ServeHTTP(http.ResponseWriter, *http.Request)
}
```

`*http.Request` is what arrived (method, URL, headers, body). `http.ResponseWriter` is how
you answer: set headers with `w.Header().Set(...)`, choose a status with
`w.WriteHeader(code)`, then write the body with `w.Write(...)` (or `fmt.Fprint(w, ...)`,
since it is an `io.Writer`). The order matters: headers are sent when the status is written,
and the status is written (as `200`) the first time you write body bytes if you didn't
choose one. A header set after that is silently ignored.

Writing a type with a `ServeHTTP` method for every page would be tedious, so the package
has an adapter:

```go
type HandlerFunc func(http.ResponseWriter, *http.Request)

func (f HandlerFunc) ServeHTTP(w http.ResponseWriter, r *http.Request) { f(w, r) }
```

`HandlerFunc` is a function *type* with a method. Converting an ordinary function,
`http.HandlerFunc(myFunc)`, gives you a value that satisfies `Handler`. That's all
`mux.HandleFunc("/x", myFunc)` does for you.

### The router: `http.ServeMux` and its patterns

A `ServeMux` is itself a `Handler`: it looks at each request, picks the registered handler
whose **pattern** matches best, and calls it. Patterns since Go 1.22 look like this:

```
[METHOD ][HOST]/PATH
```

| Pattern | Matches |
|---|---|
| `/health` | exactly `/health`, any method |
| `GET /health` | `GET` (and `HEAD`) of exactly `/health` |
| `/files/` | `/files/` and **everything below it**: a trailing slash means "this subtree" |
| `/{$}` | only `/` itself. `{$}` anchors the end of the path |
| `/` | everything: it is a subtree pattern for the whole site |
| `GET /items/{id}` | `/items/7`, `/items/abc`, one path segment, available as `r.PathValue("id")` |
| `/static/{path...}` | the rest of the path, any number of segments |

Three consequences catch people out:

1. **`/` is a catch-all.** Register a home page on `"/"` and every unknown URL gets the home
   page with a `200`. Use `"/{$}"` (or `"GET /{$}"`) when you mean the root only.
2. **The most specific pattern wins**, regardless of the order you registered them.
   `GET /items/new` beats `GET /items/{id}` for `/items/new` because it matches strictly
   fewer requests. Two patterns where neither is more specific but both match some request
   (`/a/{x}` and `/{y}/b`) are a **conflict**, and registering the second one panics at
   start-up, which is better than a silent surprise in production.
3. **Methods are part of matching.** If the path matches a pattern but the method doesn't,
   the mux answers `405 Method Not Allowed` and sets an `Allow` header listing the methods
   that would have matched. A `GET` pattern also matches `HEAD`. You don't write any of
   that yourself.

A wildcard only says "one segment is here"; it says nothing about what the segment
contains. `r.PathValue("id")` hands you a string, and turning it into a number, and deciding
that `0`, `-3` and `7.5` aren't IDs, is your handler's job:

```go
id, err := strconv.Atoi(r.PathValue("id"))
if err != nil || id < 1 {
	http.NotFound(w, r)
	return
}
```

### Why not the default mux

`http.HandleFunc` (the package-level function) registers on `http.DefaultServeMux`, a global
variable, and `http.ListenAndServe(addr, nil)` serves it. Any package your program imports
can register routes on that global in an `init` function. The classic example is
`net/http/pprof`, which adds `/debug/pprof/` endpoints that dump memory and goroutine
stacks. Import it anywhere, even through a dependency, and your public server exposes it.
Create your own mux with `http.NewServeMux()` and pass it explicitly; then the route table
is exactly what you wrote.

### Status codes you will use in this module

| Code | Meaning here |
|---|---|
| `200 OK` | the normal answer |
| `201 Created` | a POST created something (used as a placeholder in this lesson) |
| `303 See Other` | "go and GET this other URL", the answer to a successful form POST (l05, l08) |
| `400 Bad Request` | the request itself is malformed |
| `404 Not Found` | no such page or resource |
| `405 Method Not Allowed` | right path, wrong method; comes with `Allow` |
| `422 Unprocessable Entity` | well formed, but the content fails validation (l08) |
| `500 Internal Server Error` | the server's fault (l03) |

## Try it

A scratch program, separate from the challenge:

```go
package main

import (
	"fmt"
	"log"
	"net/http"
)

func main() {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /hello/{name}", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintf(w, "hello, %s\n", r.PathValue("name"))
	})
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintln(w, "root")
	})
	log.Fatal(http.ListenAndServe("localhost:8080", mux))
}
```

```bash
curl -i localhost:8080/                 # 200 root
curl -i localhost:8080/nope             # 404: "/{$}" is not a catch-all
curl -i localhost:8080/hello/sam        # 200 hello, sam
curl -i localhost:8080/hello/sam/extra  # 404: {name} is one segment
curl -i -X POST localhost:8080/hello/x  # 405, with "Allow: GET, HEAD"
curl -I localhost:8080/                 # HEAD works because GET does
```

Now change `"GET /{$}"` to `"/"` and request `/nope` again. Then add
`mux.HandleFunc("/a/{x}", ...)` and `mux.HandleFunc("/{y}/b", ...)` and watch the program
panic on start-up with a message naming both patterns.

## Common mistakes

- **The home page answers every URL.** It was registered on `"/"`. Anchor it with `{$}`.
- **`/items` gives 404 but `/items/` works** (or the other way round). A pattern without a
  trailing slash is exact; with one, it's a subtree. When you register only `/items/`, the
  mux redirects `/items` to `/items/` with a `301`.
- **`w.WriteHeader called after w.Write`** (`http: superfluous response.WriteHeader call` in
  the log). The first `Write` already sent `200`. Set headers, then status, then body.
- **Headers that never arrive.** `w.Header().Set` after the body started is ignored.
- **`panic: pattern ... conflicts with pattern ...`** at start-up. Two patterns overlap and
  neither is more specific. Make one of them more specific, or restructure the paths.
- **Old tutorials.** Anything written before Go 1.22 says the standard mux can't do methods
  or wildcards, and reaches for a third-party router. That's no longer true.

## Check yourself

1. You register `GET /reports/` and `GET /reports/{id}`. Which handles `/reports/9`? And
   `/reports/9/raw`?
2. A client sends `PATCH /note/view/3` to the challenge app. What comes back, and who
   wrote the response?
3. Why can a plain function be passed to `mux.Handle` after converting it with
   `http.HandlerFunc`, when `Handle` wants a `Handler`?
4. Name a way a dependency you never call could add routes to a server that uses
   `http.DefaultServeMux`.
5. A handler sets `Content-Type` after calling `fmt.Fprint(w, ...)`. What does the client
   see?

<details>
<summary>Answers</summary>

1. `/reports/9` goes to `GET /reports/{id}`: both match, and the wildcard pattern is more
   specific than the subtree. `/reports/9/raw` only matches the subtree pattern
   `GET /reports/`, because `{id}` is exactly one segment.
2. `405 Method Not Allowed` with `Allow: GET, HEAD`. The mux writes it; your handler never
   runs.
3. `http.HandlerFunc` is a function type with a `ServeHTTP` method that calls the function,
   so the converted value satisfies the `Handler` interface.
4. An `init` function in an imported package calling `http.HandleFunc` (the package-level
   one). `net/http/pprof` does exactly this.
5. Whatever `Content-Type` net/http sniffed from the first bytes of the body: headers were
   sent with the first write, so the later `Set` has no effect.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 2.1-2.5 and 2.10 (project setup, routing, wildcards,
  method-based routing, the `Handler` interface).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 10 (modules, packages and imports), ch. 13
  ("The Server" in the standard library chapter).
- [net/http `ServeMux` documentation](https://pkg.go.dev/net/http#ServeMux), the precise
  rules for patterns, precedence and conflicts.
- Go blog: [Routing Enhancements for Go 1.22](https://go.dev/blog/routing-enhancements).
- [`go mod init` reference](https://go.dev/ref/mod#go-mod-init).
