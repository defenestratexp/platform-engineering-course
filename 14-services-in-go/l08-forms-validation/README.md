# l08 Forms and validation

By the end you can serve an HTML form, read a submitted form safely (size limits, encoding
errors), validate every field on the server, answer with the right status codes (`400`,
`422`, `303`), show the form again with the user's input and a message per field, and keep
validation helpers in a package other forms can reuse.

## Why it matters on a platform team

Every internal tool ends up with a form: a deploy request, an access request, a config
editor. Client-side checks are a convenience for the user; the server's checks are the only
ones that count, because anyone can send any bytes with `curl`. The same thinking applies
to JSON APIs and admission webhooks: parse defensively, validate everything, reject with a
status code that tells the client whether retrying the same request could ever work.

## Concepts

### How a form arrives

A `<form method="POST">` with no `enctype` sends its fields as
`application/x-www-form-urlencoded`: `name=value` pairs joined by `&`, each part
percent-encoded, in the request body.

```
title=Disk+full&body=Clear+%2Fvar%2Flog&expires=7
```

`r.ParseForm()` reads that body and fills two maps:

- `r.PostForm`: fields from the body only (for `POST`, `PUT`, `PATCH`).
- `r.Form`: body fields **and** URL query parameters, merged.

Read from `r.PostForm` for submitted forms. With `r.Form` an attacker can supply a field
through the query string that you thought could only come from the form.
`r.PostForm.Get("title")` returns the first value for the key, or `""` when it's missing.
Use `r.PostForm["tag"]` when a field can repeat (checkboxes, multi-selects).

`ParseForm` returns an error when the body can't be decoded: invalid percent-encoding such
as `%zz`, or a body larger than the limit. That is the client's fault, so it's a `400 Bad
Request`, and there is no point showing the form again: the request never made sense.

### Limiting the body

For url-encoded forms `ParseForm` stops at 10 MB by default. Most forms need far less. Set
your own limit before parsing:

```go
r.Body = http.MaxBytesReader(w, r.Body, 32<<10) // 32 KiB
if err := r.ParseForm(); err != nil {
	// too large, or badly encoded
}
```

`MaxBytesReader` returns an error once the limit is passed and tells the server to close
the connection afterwards, so a client can't keep streaming a huge body at you.

### Validation: 400 vs 422

| Situation | Status | Show the form again? |
|---|---|---|
| body can't be parsed | `400 Bad Request` | no |
| parsed, but a field is missing or invalid | `422 Unprocessable Entity` | yes, with messages and the user's input |
| valid | do the work, then `303 See Other` to the result | no |

`422` says "I understood the request, and its content is wrong". A client that retries the
same request will get the same answer, and a browser user needs to see why. Validation runs
on every field, so the user gets every problem at once instead of one per submission.

### Characters, bytes and runes

A Go `string` is a sequence of bytes. `len(s)` counts bytes, not characters. A title of 30
emoji is 120 bytes:

```go
s := strings.Repeat("🌱", 30)
fmt.Println(len(s), utf8.RuneCountInString(s)) // 120 30
```

When a rule says "at most 100 characters", count runes with `unicode/utf8`. Count bytes
only when the limit really is about storage (a byte budget, a protocol field). Check what
the database column means too: MySQL's `VARCHAR(100)` in `utf8mb4` holds 100 characters.

### Numbers and choices

A radio button or select arrives as a string. Convert it (`strconv.Atoi`) and then check it
against the allowed set; a client can send any value, not just the ones your HTML offers. A
conversion failure for a field the user filled in is a validation problem for that field
(`422` with a message), not a malformed request.

### Post/Redirect/Get

If a successful POST answers with a page directly, the browser's reload button repeats the
POST, and the user gets a "confirm form resubmission" prompt and possibly a duplicate
record. Instead, answer with a redirect:

```go
http.Redirect(w, r, "/orders/41", http.StatusSeeOther)
```

`303 See Other` tells the client to fetch the new location with **GET**, whatever the
original method was. (`302` historically also meant that in practice, but `303` says it
explicitly; `307` and `308` keep the method, which is exactly what you don't want here.)

### Re-displaying the form

When validation fails, render the same template with:

- the values the user typed (so they don't retype everything), except secrets such as
  passwords;
- one message next to each bad field.

A struct holding both keeps handlers short:

```go
type ticketForm struct {
	Summary  string
	Priority int
	Errors   map[string]string // field name -> message
}
```

`html/template` escapes the values you put back into `value="..."` attributes and textarea
contents, so a value containing `"><script>` can't break out of the attribute.

### A reusable validator package

The checks themselves ("not blank", "at most N characters", "one of these values", "looks
like an email address") are the same in every form. Put them in their own package (for
example `internal/validator`) as small pure functions plus a type that collects
per-field problems. Pure functions are trivial to unit test (l14), and the signup and login
forms in l11 reuse them. A generic helper is a natural fit for "one of":

```go
func OneOf[T comparable](v T, allowed ...T) bool { return slices.Contains(allowed, v) }
```

## Try it

```go
package main

import (
	"fmt"
	"log"
	"net/http"
	"unicode/utf8"
)

func main() {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /echo", func(w http.ResponseWriter, r *http.Request) {
		r.Body = http.MaxBytesReader(w, r.Body, 1024)
		if err := r.ParseForm(); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		v := r.PostForm.Get("v")
		fmt.Fprintf(w, "bytes=%d runes=%d query=%q\n", len(v), utf8.RuneCountInString(v), r.Form.Get("q"))
	})
	log.Fatal(http.ListenAndServe("localhost:8080", mux))
}
```

```bash
curl -s localhost:8080/echo --data-urlencode 'v=héllo'           # bytes=6 runes=5
curl -s 'localhost:8080/echo?q=sneaky' -d 'v=x'                   # r.Form sees the query too
curl -si localhost:8080/echo -H 'Content-Type: application/x-www-form-urlencoded' \
     --data-binary 'v=%zz'                                         # 400: invalid URL escape
head -c 5000 /dev/zero | tr '\0' a | curl -si localhost:8080/echo --data-binary @- \
     -H 'Content-Type: application/x-www-form-urlencoded'          # 400: request body too large
```

Then write a tiny form page that POSTs to a handler answering `200` with a page, submit it
in a browser, and press reload. Change the success path to a `303` and reload again.

## Common mistakes

- **`invalid URL escape "%zz"` returned as a 500.** A parse error is the client's fault:
  `400`.
- **Emoji titles rejected as too long.** `len` counts bytes; count runes.
- **Reading `r.Form` instead of `r.PostForm`.** Query parameters leak into form values.
- **Forgetting to `ParseForm`.** `r.PostForm` is nil and every field reads as empty, so
  every submission "fails validation".
- **Returning `200` on validation failure.** Monitoring and tests can no longer tell a
  failed submission from a successful one. Use `422`.
- **Redirecting with `302` or `307` after a POST.** `307` re-POSTs to the new URL.
- **Putting the password back into the form** on a validation error. It then sits in the
  HTML source and possibly in caches.

## Check yourself

1. What is the difference between `r.Form` and `r.PostForm`, and which should a POST handler
   read?
2. Why is a body with `%zz` in it a `400` but an empty title a `422`?
3. `len("naïve")` returns 6. Why?
4. What does the browser do differently after a `303` compared with a `307`?
5. Where does the default 10 MB limit on form bodies come from, and how do you lower it?
6. Why is an `expires=3` submission a validation error even though your HTML only offers 1,
   7 and 365?

<details>
<summary>Answers</summary>

1. `r.PostForm` holds body fields only; `r.Form` merges body fields with the URL query
   string. Read `r.PostForm`, so a query parameter can't masquerade as a form field.
2. `%zz` can't be decoded at all, so the request is malformed and showing the form again
   would make no sense. An empty title is a well-formed request whose content breaks a rule:
   the form is shown again with a message.
3. `ï` is two bytes in UTF-8, and `len` counts bytes. `utf8.RuneCountInString` gives 5.
4. After `303` it follows the `Location` with GET. After `307` it repeats the original
   method and body (a POST stays a POST).
5. `ParseForm` reads at most 10 MB of a url-encoded body when the body isn't already
   limited. Wrap `r.Body` in `http.MaxBytesReader` with a smaller limit before parsing.
6. The server can't trust the HTML. Anyone can send any value with curl or a modified page.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 7 (forms, parsing, validation, re-displaying errors,
  validation helpers).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 2 (strings, bytes and runes), ch. 8 (generics,
  for helpers such as "one of").
- [net/http `Request.ParseForm`](https://pkg.go.dev/net/http#Request.ParseForm) and
  [`MaxBytesReader`](https://pkg.go.dev/net/http#MaxBytesReader).
- [unicode/utf8](https://pkg.go.dev/unicode/utf8), [strconv](https://pkg.go.dev/strconv).
- MDN: [Sending form data](https://developer.mozilla.org/en-US/docs/Learn/Forms/Sending_and_retrieving_form_data),
  [303 See Other](https://developer.mozilla.org/en-US/docs/Web/HTTP/Status/303),
  [422](https://developer.mozilla.org/en-US/docs/Web/HTTP/Status/422).
- [OWASP Input Validation Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Input_Validation_Cheat_Sheet.html).
