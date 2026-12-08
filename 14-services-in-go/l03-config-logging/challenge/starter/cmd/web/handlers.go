package main

import (
	"fmt"
	"html/template"
	"log"
	"net/http"
	"strconv"
)

func showHome(w http.ResponseWriter, r *http.Request) {
	// The page template defines "pagetitle" and "content"; the layout uses both,
	// so the layout is the template to execute.
	ts, err := template.ParseFiles(
		"./assets/templates/layout.html",
		"./assets/templates/partials/nav.html",
		"./assets/templates/pages/home.html",
	)
	if err != nil {
		log.Print(err)
		http.Error(w, "internal server error", http.StatusInternalServerError)
		return
	}
	if err := ts.ExecuteTemplate(w, "layout", nil); err != nil {
		log.Print(err)
		http.Error(w, "internal server error", http.StatusInternalServerError)
	}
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
