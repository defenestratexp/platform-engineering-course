package main

import (
	"bytes"
	"fmt"
	"net/http"
	"runtime/debug"
	"time"
)

// internalError is for failures that are the server's fault. The details go
// to the log, where an operator can read them; the client learns only that
// something went wrong.
func (app *site) internalError(w http.ResponseWriter, r *http.Request, err error) {
	app.log.Error("request failed",
		"err", err,
		"method", r.Method,
		"uri", r.URL.RequestURI(),
	)
	if app.debug {
		// Debug mode is for a developer's own machine: the response shows
		// exactly what the log shows, plus where it happened.
		http.Error(w, fmt.Sprintf("%v\n\n%s", err, debug.Stack()), http.StatusInternalServerError)
		return
	}
	http.Error(w, http.StatusText(http.StatusInternalServerError), http.StatusInternalServerError)
}

// clientFault answers a request the client got wrong, with the standard text
// for the status code.
func (app *site) clientFault(w http.ResponseWriter, status int) {
	http.Error(w, http.StatusText(status), status)
}

// newPageData fills in what every page shows, so handlers only add their own.
func (app *site) newPageData(r *http.Request) pageData {
	return pageData{
		Year: time.Now().Year(),
		// PopString reads and deletes in one step: a flash is shown once.
		Flash:           app.sessions.PopString(r.Context(), sessFlash),
		IsAuthenticated: app.isAuthenticated(r),
		CSRFToken:       app.csrfToken(r),
	}
}

// render executes a cached page into a buffer first. Only a complete page is
// sent; a template error becomes a clean 500 instead of half a page with a
// 200 status already on the wire.
func (app *site) render(w http.ResponseWriter, r *http.Request, status int, page string, data pageData) {
	ts, ok := app.pages[page]
	if !ok {
		app.internalError(w, r, fmt.Errorf("no template called %q", page))
		return
	}
	var buf bytes.Buffer
	if err := ts.ExecuteTemplate(&buf, "layout", data); err != nil {
		app.internalError(w, r, err)
		return
	}
	w.WriteHeader(status)
	buf.WriteTo(w)
}
