# l02 Project layout, HTML templates and static files

By the end you can lay out a Go web project the way most teams expect to find one, render a
full HTML page from a layout, a partial and a page template with `html/template`, and serve
CSS and other static files safely with `http.FileServer`.

## Why it matters on a platform team

Internal tools grow user interfaces: a status page, a self-service form, a dashboard for a
migration. They are usually written by people whose main job is infrastructure, and the
same two problems show up every time. Templates get copied page by page until changing the
header means editing twelve files, and a static file handler gets wired up in a way that
serves more of the disk than anyone intended. Both are cheap to get right on day one.

## Concepts

### A layout people can navigate

Go doesn't force a layout, but a common one is:

```
work/
  go.mod
  cmd/web/            the executable: main, handlers, routes
  internal/           packages only this module may import
  assets/
    templates/        HTML templates
    static/           CSS, images, JavaScript served as-is
```

`cmd/` holds one directory per binary. `internal/` is special to the compiler: a package
under `a/b/internal/...` can be imported only by code rooted at `a/b`. Anything you put
there is private to your module, so you can change its API without breaking anyone. Non-Go
files (templates, CSS) live outside the Go packages so designers and reviewers can find them.

### `html/template` in one page

A template is text with **actions** in `{{ }}`. The dot, `.`, is the data you passed in:

```html
<p>Hello, {{.Name}}. You have {{len .Alerts}} open alerts.</p>
```

Templates can **define** named blocks and **invoke** other named blocks:

```html
{{define "frame"}}<!doctype html>
<html><head><title>{{template "heading" .}}</title></head>
<body>{{template "nav" .}}<main>{{template "body" .}}</main></body></html>
{{end}}
```

```html
{{define "heading"}}Dashboard{{end}}
{{define "body"}}<p>All green.</p>{{end}}
```

Parse the files together and they share one namespace of names. Executing `"frame"` pulls
in whatever `"heading"`, `"nav"` and `"body"` mean in *this* set of files. That's the
inheritance trick: each page file supplies its own definitions of the blocks the layout
asks for, and you always execute the layout.

```go
ts, err := template.ParseFiles("frame.html", "nav.html", "dashboard.html")
if err != nil { ... }
err = ts.ExecuteTemplate(w, "frame", data)
```

`{{template "x" .}}` fails at execution time if `x` was never defined. `{{block "x" .}}
default {{end}}` defines and invokes in one go, so a page can override it but doesn't have
to.

Why `html/template` and not `text/template`? The HTML package understands where in a
document each action sits (element text, an attribute, a URL, inside `<script>`) and escapes
the value for that context. You'll lean on that in l06.

### Parsing errors vs execution errors

Two separate failure points:

- **Parsing** (`ParseFiles`) fails on a missing file or bad syntax: `template: dashboard.html:3:
  unexpected "}" in operand`.
- **Executing** (`ExecuteTemplate`) fails on a missing named template, a field that doesn't
  exist on the data, or a function that returns an error. By then you may already have
  written part of the page to the client. l06 deals with that properly; for now, log the
  error and send a plain 500 when you can.

### Serving static files

`http.FileServer(http.Dir("./assets/static"))` returns a handler that maps the request path
onto files in that directory. It sets `Content-Type` from the file extension, supports
`If-Modified-Since` and range requests, and cleans the path so `..` can't climb out of the
root.

The catch is the prefix. If you mount it at `/static/`, the request path is
`/static/css/site.css`, and the file server would look for
`./assets/static/static/css/site.css`. `http.StripPrefix("/static", fs)` removes the prefix
before the file server sees it:

```
request:            /static/css/site.css
after StripPrefix:  /css/site.css
file on disk:       ./assets/static/css/site.css
```

Two behaviours worth knowing:

- A request for a directory with no `index.html` returns an HTML **listing** of its files.
  Usually harmless for CSS, but it is information you didn't mean to publish.
- The `http.Dir` root is a boundary only for the file server. Symlinks inside it are
  followed. Don't point it at a directory that holds anything else.

## Try it

In a scratch directory:

```bash
mkdir -p tpl/static && cd tpl && go mod init example.com/tpl
printf 'body { color: teal; }\n' > static/a.css
cat > frame.html <<'EOF'
{{define "frame"}}<!doctype html><title>{{template "heading" .}}</title>
<link rel="stylesheet" href="/static/a.css"><h1>{{template "heading" .}}</h1>{{end}}
EOF
cat > page.html <<'EOF'
{{define "heading"}}Hello from {{.}}{{end}}
EOF
```

```go
package main

import (
	"html/template"
	"log"
	"net/http"
)

func main() {
	mux := http.NewServeMux()
	mux.Handle("GET /static/", http.StripPrefix("/static", http.FileServer(http.Dir("./static"))))
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		ts, err := template.ParseFiles("frame.html", "page.html")
		if err != nil {
			log.Print(err)
			http.Error(w, "internal error", http.StatusInternalServerError)
			return
		}
		if err := ts.ExecuteTemplate(w, "frame", "a template"); err != nil {
			log.Print(err)
		}
	})
	log.Fatal(http.ListenAndServe("localhost:8080", mux))
}
```

```bash
curl -s localhost:8080/                 # <title>Hello from a template</title> ...
curl -sI localhost:8080/static/a.css    # Content-Type: text/css; charset=utf-8
curl -s localhost:8080/static/          # a directory listing: <a href="a.css">a.css</a>
curl -si --path-as-is localhost:8080/static/../go.mod | head -1   # not your go.mod
```

Now execute `"heading"` instead of `"frame"`: you get only the heading text, no document.
Rename `page.html` and watch `ParseFiles` fail with `open page.html: no such file or
directory`.

## Common mistakes

- **Executing the page template instead of the layout.** `ExecuteTemplate(w, "page.html",
  ...)` runs only that file's top level, which is just the whitespace between its
  `define`s: you get an empty page with a `200`. Execute the name you gave the layout with
  `define`.
- **`html/template: "frame" is undefined`.** The define name and the execute name differ,
  or the file holding it wasn't in the `ParseFiles` list.
- **CSS returns 404.** The prefix wasn't stripped, or the path given to `http.Dir` is
  relative to a different working directory than you think. Relative paths resolve from
  where the process was started, not where the source file is.
- **CSS served as `text/plain`.** The browser refuses it under a strict content-type policy.
  Usually a misspelled extension, or a handler writing the file itself instead of the file
  server.
- **Templates in the binary's directory, run from somewhere else.** Same relative-path
  problem. l13 removes it by embedding the files.

## Check yourself

1. Three files define `"frame"`, `"heading"` and `"body"`. Which name do you execute, and
   why does that give you the right page?
2. What does `internal/` stop, and who enforces it?
3. Walk `/static/img/logo.png` through `StripPrefix("/static", ...)` and
   `http.Dir("./assets/static")`. Which file is opened?
4. What does the file server return for a directory without `index.html`, and why might you
   not want that?
5. Name one error you'll only see when executing a template, not when parsing it.

<details>
<summary>Answers</summary>

1. `"frame"`, the layout. It invokes `"heading"` and `"body"`, and the page file in the set
   decides what those mean.
2. Imports of the package from outside the subtree that contains the `internal` directory.
   The Go compiler refuses them (`use of internal package ... not allowed`).
3. After stripping, `/img/logo.png`; the file opened is `./assets/static/img/logo.png`.
4. An HTML listing of the directory's entries. It publishes file names you never linked to.
5. Invoking a template name that was never defined, or referencing a field that doesn't
   exist on the data value.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 2.6-2.9 (customising responses, project structure, HTML
  templating and inheritance, serving static files).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 10 (the `internal` package rule).
- [html/template](https://pkg.go.dev/html/template) and
  [text/template](https://pkg.go.dev/text/template) (the action syntax is documented here).
- [http.FileServer](https://pkg.go.dev/net/http#FileServer),
  [http.StripPrefix](https://pkg.go.dev/net/http#StripPrefix).
- [Go modules reference: internal packages](https://go.dev/doc/go1.4#internalpackages).
