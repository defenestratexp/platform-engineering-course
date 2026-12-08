# l06 challenge: render real notes, safely

**Type:** build to a contract. **Time:** about 2 hours. **Needs:** Go 1.25+, Docker, curl.

The app now reads notes from MySQL but shows them as plain text. Render them as proper
pages, from templates parsed once, without ever sending half a page or an unescaped title.

## The lab database

`./setup.sh` recreates **`course-m14-mysql`** with the `notebin` database, the `notes` table,
seed rows and the `web` account, exactly as l05 started. `../../lib-notebin/db dsn` prints
the app's DSN; `../../lib-notebin/db root -e '...'` lets you add test rows. Throwaway;
teardown removes it.

## The task

`./setup.sh` copies the app as it stands after l05 into `work/` (the MySQL driver is
vendored; don't run `go mod tidy` offline). Change it so that:

- **`GET /`** is an HTML page (`text/html`) listing the **ten newest** unexpired notes, each
  title linked to `/note/view/<id>`.
- **`GET /note/view/{id}`** is an HTML page with the note's title, body, and its created and
  expiry dates in a **human-friendly** format, not Go's default
  `2026-04-02 10:15:00 +0000 UTC`. Missing or expired notes are still `404`.
- Every page shows the **current year** (UTC) in its footer, set in one place for all pages.
- User content is **escaped**: a note titled `<script>alert(1)</script>` shows as text.
- Templates are **parsed once at start-up** into a cache. If a page template doesn't parse,
  the app **exits non-zero at start-up**. Keep the page templates in
  `work/assets/templates/pages/`, where the starter has them: `verify.sh` breaks a copy of
  one there to check this.
- Rendering is buffered: a template execution error gives a clean `500`, never a `200` with
  part of a page.

`verify.sh` inserts one note whose title is a `<script>` tag (and deletes it afterwards),
checks the list, the links, the escaping, the dates and the year, then starts a copy of your
app with a broken page template and expects it to refuse to start.

## Setup

```bash
./setup.sh
cd work
go run ./cmd/web -dsn="$(../../../lib-notebin/db dsn)"
```

## Done when

```bash
cd ..
./verify.sh       # exit 0 = PASS
```

And you can explain why buffered rendering changes what a client sees on a template error.

## Rules

- **No AI assistance.** `go doc html/template`, `go doc time.Time.Format` and the tutorial
  are your references.
- Don't edit `verify.sh` or `starter/`. Work only in `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes course-m14-mysql; work/ stays
```
