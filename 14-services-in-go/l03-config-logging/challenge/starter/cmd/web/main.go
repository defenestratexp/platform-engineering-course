// Command web serves notebin, a small site for sharing plain-text notes.
package main

import (
	"log"
	"net/http"
)

func main() {
	mux := http.NewServeMux()

	// Everything under assets/static is public. StripPrefix turns
	// "/static/css/main.css" into "/css/main.css" before the file server
	// looks it up under ./assets/static.
	static := http.FileServer(http.Dir("./assets/static"))
	mux.Handle("GET /static/", http.StripPrefix("/static", static))

	mux.HandleFunc("GET /{$}", showHome)
	mux.HandleFunc("GET /note/view/{id}", showNote)
	mux.HandleFunc("GET /note/create", newNoteForm)
	mux.HandleFunc("POST /note/create", createNote)

	log.Print("notebin listening on :4000")
	log.Fatal(http.ListenAndServe(":4000", mux))
}
