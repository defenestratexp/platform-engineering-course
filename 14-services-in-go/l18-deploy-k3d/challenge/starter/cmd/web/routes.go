package main

import (
	"net/http"

	"example.com/notebin/assets"
)

// handler is the one place that says which URL goes to which handler, and
// which middleware every request passes through.
func (app *site) handler() http.Handler {
	mux := http.NewServeMux()

	// Static files come from the binary. The embedded paths already start
	// with "static/", so the URL path maps straight onto them. They need no
	// session: loading one would cost a database round trip per stylesheet.
	mux.Handle("GET /static/", http.FileServerFS(assets.Files))

	// A plain liveness answer: no session, no database.
	mux.HandleFunc("GET /ping", ping)

	// Every page: cross-origin check, session, CSRF token check, then who
	// the user is.
	cop := http.NewCrossOriginProtection()
	page := func(h http.HandlerFunc) http.Handler {
		return chain(h, cop.Handler, app.sessions.LoadAndSave, app.checkCSRF, app.authenticate)
	}
	// Pages only a logged-in user may see.
	private := func(h http.HandlerFunc) http.Handler {
		return page(chain(h, app.requireLogin).ServeHTTP)
	}

	// The JSON API: no session, no cookies, no CSRF.
	mux.HandleFunc("GET /api/notes/{id}", app.apiNote)

	mux.Handle("GET /{$}", page(app.showHome))
	mux.Handle("GET /note/view/{id}", page(app.showNote))
	mux.Handle("GET /user/signup", page(app.signupPage))
	mux.Handle("POST /user/signup", page(app.signup))
	mux.Handle("GET /user/login", page(app.loginPage))
	mux.Handle("POST /user/login", page(app.login))

	mux.Handle("GET /note/create", private(app.newNoteForm))
	mux.Handle("POST /note/create", private(app.createNote))
	mux.Handle("POST /user/logout", private(app.logout))
	mux.Handle("GET /account", private(app.account))
	mux.Handle("GET /account/password", private(app.passwordPage))
	mux.Handle("POST /account/password", private(app.changePassword))

	// Outermost first: recovery must wrap everything so it can catch a panic
	// from any layer, including the logger.
	return chain(mux, app.recoverPanics, app.logRequests, securityHeaders)
}
