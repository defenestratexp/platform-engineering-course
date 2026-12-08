package main

import "net/http"

// handler is the one place that says which URL goes to which handler, and
// which middleware every request passes through.
func (app *site) handler() http.Handler {
	mux := http.NewServeMux()

	// Static files need no session: loading one would cost a database
	// round trip per stylesheet.
	static := http.FileServer(http.Dir("./assets/static"))
	mux.Handle("GET /static/", http.StripPrefix("/static", static))

	// Pages load the session before the handler runs and save it after.
	page := func(h http.HandlerFunc) http.Handler {
		return chain(h, app.sessions.LoadAndSave)
	}
	mux.Handle("GET /{$}", page(app.showHome))
	mux.Handle("GET /note/view/{id}", page(app.showNote))
	mux.Handle("GET /note/create", page(app.newNoteForm))
	mux.Handle("POST /note/create", page(app.createNote))

	// Outermost first: recovery must wrap everything so it can catch a panic
	// from any layer, including the logger.
	return chain(mux, app.recoverPanics, app.logRequests, securityHeaders)
}
