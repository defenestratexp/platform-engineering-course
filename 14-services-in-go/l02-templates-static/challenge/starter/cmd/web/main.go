// Command web serves notebin, a small site for sharing plain-text notes.
package main

import (
	"fmt"
	"log"
	"net/http"
	"strconv"
)

func main() {
	mux := http.NewServeMux()
	// "{$}" anchors the pattern: only "/" itself matches, not every path.
	mux.HandleFunc("GET /{$}", showHome)
	mux.HandleFunc("GET /note/view/{id}", showNote)
	mux.HandleFunc("GET /note/create", newNoteForm)
	mux.HandleFunc("POST /note/create", createNote)

	log.Print("notebin listening on :4000")
	log.Fatal(http.ListenAndServe(":4000", mux))
}

func showHome(w http.ResponseWriter, r *http.Request) {
	fmt.Fprintln(w, "notebin: the latest notes will be listed here.")
}

func showNote(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.Atoi(r.PathValue("id"))
	if err != nil || id < 1 {
		http.NotFound(w, r)
		return
	}
	fmt.Fprintf(w, "Note #%d will be shown here.\n", id)
}

func newNoteForm(w http.ResponseWriter, r *http.Request) {
	fmt.Fprintln(w, "A form for writing a new note will go here.")
}

func createNote(w http.ResponseWriter, r *http.Request) {
	w.WriteHeader(http.StatusCreated)
	fmt.Fprintln(w, "Pretend a note was saved.")
}
