# l13 One binary: embedding templates and static files

By the end you can compile a service's templates and static assets into its binary with
`//go:embed`, serve and parse them through the `io/fs` interfaces, explain which files an
embed pattern picks up and which it silently skips, and say what must never be embedded.

## Why it matters on a platform team

A service that needs files beside its binary needs them in the right place, at the right
version, with the right working directory, on every machine and in every image. Each of those
is a way to fail a deploy ("template not found" at 3 a.m. because the container's working
directory changed). A single self-contained binary is the easiest artifact to build into a
minimal image (l16), to roll back, and to reason about: the version you deployed *is* the
version of every page and stylesheet. The same technique ships SQL migrations, default
configs and OpenAPI specs inside Go tools you'll meet on any platform team.

## Concepts

### The `//go:embed` directive

The `embed` package and a comment directive tell the compiler to copy files into the binary
at build time:

```go
package webassets

import "embed"

//go:embed pages static
var Files embed.FS
```

The rules are strict, and every one of them shows up as a compile error:

- The directive goes immediately above a **package-level** `var` (not inside a function).
- The variable's type is `string` or `[]byte` (one file), or `embed.FS` (any number).
- Patterns are paths **relative to the directory of the Go file** containing the directive,
  using forward slashes. They can't contain `.` or `..` elements and can't start with `/`,
  so you can only embed files at or below that package's directory. That forces the
  directive to live in a package next to the assets (often a tiny package that exists only
  for this), not in `cmd/web`.
- Every pattern must match at least one file, or the build fails.
- Files must be inside the module; symlinks and irregular files are rejected.

### What a directory pattern skips

Naming a directory embeds everything under it **except** files and directories whose names
start with `.` or `_`. That's deliberate (it keeps editor swap files and `.DS_Store` out),
and occasionally surprising (`_partials/` vanishes). Prefix a pattern with `all:` to include
them, or name such files explicitly.

### `embed.FS` is an `fs.FS`

`embed.FS` is read-only and implements the `io/fs` interfaces: `Open`, `ReadFile`,
`ReadDir`. Paths inside it are relative to the package directory and use `/` on every OS:
the stylesheet in the example above is `static/css/site.css`, never `./static/...` and
never with a leading `/`.

Because the standard library speaks `fs.FS`, most code that used to take a directory name
can take a filesystem instead:

| Disk-based | `fs.FS`-based |
|---|---|
| `filepath.Glob("pages/*.html")` | `fs.Glob(fsys, "pages/*.html")` |
| `template.ParseFiles(a, b)` | `template.ParseFS(fsys, patternA, patternB)` (patterns allowed) |
| `http.FileServer(http.Dir("static"))` | `http.FileServerFS(fsys)` (Go 1.22+) |
| `os.ReadFile(p)` | `fs.ReadFile(fsys, p)` |

`fs.Sub(fsys, "static")` gives you a view rooted at a subdirectory, which is handy when
the URL paths don't line up with the embedded paths.

Writing your loading code against `fs.FS` has a testing benefit too: tests can hand it a
`fstest.MapFS` built in memory.

### Lining up URL paths with embedded paths

The file server maps the request's URL path onto the filesystem. If the embedded files sit
under `static/` and the URLs are `/static/...`, then `/static/css/site.css` already *is*
the embedded path (minus the leading slash), so no `StripPrefix` is needed. If you mounted
the file server at `/assets/` instead, you'd strip `/assets` and use `fs.Sub(..., "static")`.
Draw the path before and after each step once, and the 404s stop being mysterious.

### What must never be embedded

Anything secret or anything that differs per environment: TLS private keys, passwords,
tokens, per-environment config. An embedded file is in the binary forever, in every copy
of every image, in every registry it was pushed to, readable with `strings`. The TLS
certificate and key stay on disk (and in l16 become flags pointing at a mounted secret).

### Build-time cost

The bytes are in the binary, so it grows by the size of the assets, and changing a
stylesheet means rebuilding. `go build` notices embedded files changing and rebuilds; you
don't need to clean anything.

## Try it

A scratch module, outside the challenge:

```bash
mkdir -p /tmp/embedtry/web/static/css /tmp/embedtry/web/static/_drafts && cd /tmp/embedtry
go mod init example.com/embedtry
echo 'body{color:teal}' > web/static/css/site.css
echo 'secret draft'    > web/static/_drafts/plan.txt
echo 'hidden'          > web/static/.env
```

`web/web.go`:

```go
package web

import "embed"

//go:embed static
var Static embed.FS
```

`main.go`:

```go
package main

import (
	"fmt"
	"io/fs"
	"log"
	"net/http"

	"example.com/embedtry/web"
)

func main() {
	fs.WalkDir(web.Static, ".", func(p string, d fs.DirEntry, err error) error {
		fmt.Println(p)
		return err
	})
	log.Fatal(http.ListenAndServe("localhost:8080", http.FileServerFS(web.Static)))
}
```

```bash
go run .                                     # lists ., static, static/css, static/css/site.css
curl -i localhost:8080/static/css/site.css   # 200, text/css
curl -i localhost:8080/static/.env           # 404: never embedded
```

Change the directive to `//go:embed all:static`, run again, and the draft and `.env`
appear. Then try `//go:embed ../README.md` and read the compile error.

## Common mistakes

- **`pattern static: no matching files found`** at build time. The pattern is relative to
  the Go file's directory, not the module root or your working directory.
- **`invalid pattern syntax`** or **`pattern ../x: invalid pattern syntax`**. Embedding can't
  climb out of the package directory; move the directive.
- **`go:embed only allowed in Go files that import "embed"`**. Add `import "embed"` (a
  blank import `_ "embed"` is enough for `string`/`[]byte` variables).
- **Templates parse but every page is a 404 for static files.** The URL path and the
  embedded path don't line up: you're stripping a prefix that should stay, or not stripping
  one that should go.
- **`template: pattern matches no files: ./templates/*.html`**. `fs.FS` paths have no `./`
  and no leading `/`.
- **A file you expected is missing at run time**, no error anywhere. Its name starts with
  `_` or `.`.

## Check yourself

1. Why can't the `//go:embed` directive live in `cmd/web/main.go` when the assets are in
   `assets/` at the module root?
2. You embed `templates` and one partial is named `_footer.html`. What happens, and what
   are two ways to fix it?
3. With files embedded under `static/` and a file server on `/static/`, do you need
   `http.StripPrefix`? What would happen if you used it?
4. Why must the TLS key stay out of the embedded filesystem, even in a private image?
5. What does writing your template loader against `fs.FS` buy you in tests?

<details>
<summary>Answers</summary>

1. Embed patterns are relative to the directory of the file with the directive and may not
   use `..`, so code in `cmd/web` can't reach `assets/`. The directive has to be in a package
   at or above the files, such as one in `assets/` itself.
2. It isn't embedded (names starting with `_` are skipped), so parsing a pattern that
   expects it fails or the page renders without it. Rename it, or use `all:templates`, or
   list the file explicitly.
3. No: `/static/css/x.css` is already the embedded path. Stripping `/static` would make the
   server look for `css/x.css`, which doesn't exist, so everything 404s.
4. Anyone with the binary or the image (every registry, cache and laptop it's copied to)
   can extract it, and rotating it means rebuilding and redeploying. Secrets belong in
   runtime configuration that can be rotated and access-controlled.
5. Tests can pass a `fstest.MapFS` with tiny or deliberately broken templates, without
   touching disk or the real assets.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 12 (file embedding: static files and templates).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 11 (Go tooling) for `go:embed` alongside other
  build directives.
- [embed package](https://pkg.go.dev/embed) (the full pattern rules),
  [io/fs](https://pkg.go.dev/io/fs), [testing/fstest](https://pkg.go.dev/testing/fstest),
  [`template.ParseFS`](https://pkg.go.dev/html/template#ParseFS),
  [`http.FileServerFS`](https://pkg.go.dev/net/http#FileServerFS).
