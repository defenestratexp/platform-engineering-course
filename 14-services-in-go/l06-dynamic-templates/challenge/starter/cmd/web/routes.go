package main

import "net/http"

// handler is the one place that says which URL goes to which handler.
func (app *site) handler() http.Handler {
	mux := http.NewServeMux()

	static := http.FileServer(http.Dir("./assets/static"))
	mux.Handle("GET /static/", http.StripPrefix("/static", static))

	mux.HandleFunc("GET /{$}", app.showHome)
	mux.HandleFunc("GET /note/view/{id}", app.showNote)
	mux.HandleFunc("GET /note/create", app.newNoteForm)
	mux.HandleFunc("POST /note/create", app.createNote)

	return mux
}
