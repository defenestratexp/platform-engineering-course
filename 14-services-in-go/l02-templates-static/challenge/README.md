# l02 challenge: real pages

**Type:** build to a contract. **Time:** about 1.5 hours. **Needs:** Go 1.25+, curl.

The skeleton from l01 answers with plain text. Turn the home page into a proper HTML
document built from templates, and serve the site's stylesheet.

## The task

`./setup.sh` copies the starter into `work/`: the l01 app, plus a stylesheet at
`work/assets/static/css/main.css` for you to serve. Arrange the project as the tutorial
describes (executable in `cmd/web`, templates under `assets/templates`, static files under
`assets/static`) and meet this contract. The app still listens on **`:4000`**.

| Request | Response |
|---|---|
| `GET /` | `200`, `Content-Type: text/html`, a complete document: `<html>`, a `<title>`, a `<nav>` that comes from a **partial** template, the page content, and `</html>`. No raw `{{` left in the output. The page links the stylesheet `/static/css/main.css` |
| `GET /static/css/main.css` | `200`, served as `text/css` |
| `GET /static/css/no-such-file.css` | `404` |
| `GET /static/../go.mod`, `GET /static/..%2fgo.mod` | never your `go.mod` |

The page must be built from three kinds of template: a **layout** with the document
skeleton, a **partial** for the nav, and a **page** template for the home content, executed
so that the layout wraps the page. If a template can't be loaded or executed, the client
gets a plain `500`, never a Go error message or half a page. The l01 routes keep working.

Standard library only.

## Setup

```bash
./setup.sh        # copies the starter to work/ (git-ignored)
cd work
go run ./cmd/web  # run it from work/, so relative paths like ./assets/... resolve
```

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # builds, runs on :4000 from work/, checks the table
```

`verify.sh` runs your binary with `work/` as its working directory. And you can say why the
layout is the template you execute.

### Stretch (not graded)

Stop `/static/` and `/static/css/` from returning a directory listing. Note in `MY-NOTES.md`
the approach you picked and what it costs.

## Rules

- **No AI assistance.** `go doc html/template`, `go doc net/http.FileServer` and the
  tutorial are your references.
- Don't edit `verify.sh` or `starter/`. Work only in `work/`.
- Keep `MY-NOTES.md`.
