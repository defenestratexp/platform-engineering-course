package main

import (
	"fmt"
	"html/template"
	"net/http"
	"strconv"
)

func (app *site) showHome(w http.ResponseWriter, r *http.Request) {
	ts, err := template.ParseFiles(
		"./assets/templates/layout.html",
		"./assets/templates/partials/nav.html",
		"./assets/templates/pages/home.html",
	)
	if err != nil {
		app.internalError(w, r, err)
		return
	}
	if err := ts.ExecuteTemplate(w, "layout", nil); err != nil {
		app.internalError(w, r, err)
	}
}

func (app *site) showNote(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.Atoi(r.PathValue("id"))
	if err != nil || id < 1 {
		http.NotFound(w, r)
		return
	}
	fmt.Fprintf(w, "Note #%d will be shown here.\n", id)
}

func (app *site) newNoteForm(w http.ResponseWriter, r *http.Request) {
	fmt.Fprintln(w, "A form for writing a new note will go here.")
}

func (app *site) createNote(w http.ResponseWriter, r *http.Request) {
	w.WriteHeader(http.StatusCreated)
	fmt.Fprintln(w, "Pretend a note was saved.")
}
