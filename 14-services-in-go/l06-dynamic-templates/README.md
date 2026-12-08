# l06 Dynamic templates: data, functions, a cache and safe rendering

By the end you can pass real data into `html/template` pages, use the template actions and
your own functions, parse every template once at start-up so a broken one stops the deploy
instead of a user's request, render into a buffer so a failure becomes a clean 500, and
explain what contextual escaping protects you from.

## Why it matters on a platform team

Internal pages display data that someone else controls: service names, commit messages,
ticket titles, user input. Render one of those unescaped and you've shipped a stored XSS
into the tool your on-call engineers trust most. The other failures are operational: a
template that only breaks when a rare page is requested, or a page that sends `200` and
half its HTML before failing. Both are cheap to design out.

## Concepts

### One data value per template

`ExecuteTemplate(w, name, data)` takes exactly one value; inside the template it's `.`.
When a page needs several things, wrap them in a struct:

```go
type dashboardPage struct {
	Year      int
	Incidents []Incident
	Current   Incident
}
```

Using one struct for every page, with fields a given page ignores left at their zero
values, keeps the render code simple: shared fields (the year in the footer, later a flash
message and the logged-in user) are set in one helper, and each handler fills in only its
own.

### Actions and the meaning of `.`

```html
{{if .Incidents}}
<ul>
  {{range .Incidents}}
  <li><a href="/incident/{{.ID}}">{{.Summary}}</a></li>
  {{end}}
</ul>
{{else}}
<p>Quiet day.</p>
{{end}}

{{with .Current}}<h2>{{.Summary}}</h2>{{end}}
```

- `if` tests for the zero value: `false`, `0`, `""`, nil, or an empty slice or map.
- `range` iterates; **inside it, `.` is the current element**. Use `$` to reach the
  top-level data again: `{{$.Year}}`.
- `with` runs its block only if the value is non-zero, and sets `.` to it.
- Built-in functions include `len`, `index`, `eq`, `ne`, `lt`, `and`, `or`, `not`,
  `printf`. `{{if eq .Status "open"}}` compares.

### Your own functions

Templates call functions registered in a `template.FuncMap`:

```go
funcs := template.FuncMap{
	"ago": func(t time.Time) string { return time.Since(t).Round(time.Minute).String() },
}
ts, err := template.New("x").Funcs(funcs).ParseFiles(files...)
```

`Funcs` must come **before** parsing: the parser rejects a call to a name it doesn't know
(`function "ago" not defined`). A function returns one value, or a value and an error; a
non-nil error stops execution.

Dates are a good first function. `time.Time` prints as `2026-04-02 10:15:00 +0000 UTC` by
default, which nobody wants to read. Format with a layout written in terms of Go's
reference time, `Mon Jan 2 15:04:05 MST 2006`: `t.Format("Jan 2, 2006 15:04")`. Decide the
zone explicitly (`t.UTC()`, or the user's zone) rather than inheriting the server's, and
decide what the zero time should print; usually nothing.

### Parse once, at start-up

Parsing reads files and builds trees; doing it per request is wasted work, and it hides
mistakes until someone visits the page. Build a **cache** when the program starts: for each
page file, parse the layout, the partials and that page together, and store the result in a
`map[string]*template.Template` keyed by page name. If any file fails to parse, the program
exits with the error. A typo then fails the deploy, not the first user to click a link.

`filepath.Glob("assets/templates/pages/*.html")` finds the pages. Each page gets its **own**
set, because every page defines the same block names (`"content"`, say) and one set can only
hold one definition per name.

### Render into a buffer first

`ExecuteTemplate(w, ...)` streams output as it goes. If execution fails half way (a function
returns an error, a nil pointer is dereferenced in a field chain), the status `200` and part
of the page have already gone. The client gets a broken page that claims success, and your
attempt to send a 500 produces `http: superfluous response.WriteHeader call` in the log.

Execute into a `bytes.Buffer` instead. On error, nothing has been written, so you can send a
proper 500. On success, write the status, then copy the buffer to the `ResponseWriter`. The
cost is holding one page in memory, which for HTML pages is nothing.

### Contextual escaping

`html/template` knows where each action sits and escapes for that spot:

| Template | Value | Output |
|---|---|---|
| `<p>{{.}}</p>` | `<b>hi</b>` | `<p>&lt;b&gt;hi&lt;/b&gt;</p>` |
| `<a title="{{.}}">` | `x" onclick="evil()` | `<a title="x&#34; onclick=&#34;evil()">` |
| `<a href="{{.}}">` | `javascript:alert(1)` | `<a href="#ZgotmplZ">` |
| `<script>var n = {{.}};</script>` | `"; alert(1); "` | a safely quoted JS string |

That's the whole reason to use it over `text/template` for HTML. The escape hatches,
`template.HTML`, `template.JS` and friends, mark a string as already safe. Converting user
input to one of them turns the protection off; reserve them for constants you wrote.

## Try it

```go
package main

import (
	"bytes"
	"html/template"
	"log"
	"os"
	"time"
)

type item struct {
	Name string
	When time.Time
}

const page = `{{define "page"}}<ul>{{range .}}<li title="{{.Name}}">{{.Name}} at {{short .When}}</li>{{end}}</ul>{{end}}`

func main() {
	funcs := template.FuncMap{"short": func(t time.Time) string {
		if t.IsZero() {
			return ""
		}
		return t.UTC().Format("02 Jan 15:04 MST")
	}}
	ts := template.Must(template.New("x").Funcs(funcs).Parse(page))

	data := []item{
		{"deploy <script>alert(1)</script>", time.Date(2026, 4, 2, 9, 0, 0, 0, time.UTC)},
		{`quote " in title`, time.Time{}},
	}
	var buf bytes.Buffer
	if err := ts.ExecuteTemplate(&buf, "page", data); err != nil {
		log.Fatal(err)
	}
	buf.WriteTo(os.Stdout)
}
```

```
<ul><li title="deploy &lt;script&gt;alert(1)&lt;/script&gt;">deploy &lt;script&gt;alert(1)&lt;/script&gt; at 02 Apr 09:00 UTC</li><li title="quote &#34; in title">quote &#34; in title at </li></ul>
```

Now move `.Funcs(funcs)` after `.Parse(page)`: the program panics in `template.Must` with
`function "short" not defined`. Change `{{short .When}}` to `{{.When.Foo}}`: parsing
succeeds, execution fails with `can't evaluate field Foo in type time.Time`, and because you
rendered into a buffer, nothing partial was printed.

## Common mistakes

- **`can't evaluate field Year in type main.item`.** You're inside `range` or `with`, where
  `.` is the element. Use `$.Year`.
- **`function "x" not defined`** at parse time. `Funcs` was called after `Parse`, or on a
  different template value.
- **Templates parsed per request.** Slower, and a syntax error waits for its page to be
  visited. Parse into a cache at start-up and exit on error.
- **`http: superfluous response.WriteHeader call`** in the log, and pages cut off. Executing
  straight into the `ResponseWriter` and then trying to send a 500.
- **One template set for all pages.** Every page's `"content"` overwrites the previous one;
  every page renders as the last one parsed. Parse one set per page.
- **`template.HTML(userInput)`** "because the escaping looked ugly". That's an XSS.
- **Dates in the server's local zone.** Correct on your laptop, wrong in a container set to
  UTC, or the other way round.

## Check yourself

1. Inside `{{range .Incidents}}`, how do you print the `Year` field of the page data?
2. Why must `Funcs` be called before `Parse`?
3. Your page template has a bug that only fails when a list is empty. With a start-up
   cache, when do you find out? Without it?
4. What does the client receive if execution fails half way, when you execute straight into
   the `ResponseWriter`? And with a buffer?
5. A note title is `<img src=x onerror=alert(1)>`. What does `html/template` produce in an
   element body? In an `href`?
6. Why does each page need its own parsed template set?

<details>
<summary>Answers</summary>

1. `{{$.Year}}`: `$` is always the data passed to `Execute`.
2. The parser checks every function name as it parses; a name not yet registered is a parse
   error.
3. With a cache you only find *parse* errors at start-up; an execution error that depends
   on data still waits for the data. That's what the buffer and the 500 are for. Without a
   cache, even parse errors wait for the page to be requested.
4. Directly: a `200` and a truncated page, because the header and the first bytes are
   already sent. With a buffer: a clean `500` and nothing else.
5. In element text the angle brackets become `&lt;` and `&gt;`, so it shows as text. In an
   `href` the value is also checked as a URL: unsafe schemes are replaced with `#ZgotmplZ`,
   and the rest is percent-encoded or escaped.
6. Every page defines the same block names; a set holds one definition per name, so the
   last page parsed would win for all of them.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 5 (displaying dynamic data, actions and functions,
  caching templates, catching runtime errors, common data, custom functions).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 13 (`time` formatting and the reference time).
- [html/template](https://pkg.go.dev/html/template) (the "Contexts" and "Security Model"
  sections), [text/template](https://pkg.go.dev/text/template) (actions, pipelines,
  functions).
- [time.Time.Format](https://pkg.go.dev/time#Time.Format) and the
  [layout constants](https://pkg.go.dev/time#pkg-constants).
- OWASP: [Cross Site Scripting Prevention Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Cross_Site_Scripting_Prevention_Cheat_Sheet.html).
