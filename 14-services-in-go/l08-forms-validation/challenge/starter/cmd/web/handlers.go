package main

import (
	"errors"
	"fmt"
	"net/http"
	"strconv"

	"example.com/notebin/internal/models"
)

func (app *site) showHome(w http.ResponseWriter, r *http.Request) {
	notes, err := app.notes.Recent()
	if err != nil {
		app.internalError(w, r, err)
		return
	}
	data := app.newPageData(r)
	data.Notes = notes
	app.render(w, r, http.StatusOK, "home.html", data)
}

func (app *site) showNote(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.Atoi(r.PathValue("id"))
	if err != nil || id < 1 {
		http.NotFound(w, r)
		return
	}
	note, err := app.notes.ByID(id)
	if errors.Is(err, models.ErrNotFound) {
		http.NotFound(w, r)
		return
	} else if err != nil {
		app.internalError(w, r, err)
		return
	}
	data := app.newPageData(r)
	data.Note = note
	app.render(w, r, http.StatusOK, "view.html", data)
}

func (app *site) newNoteForm(w http.ResponseWriter, r *http.Request) {
	fmt.Fprintln(w, "A form for writing a new note will go here.")
}

func (app *site) createNote(w http.ResponseWriter, r *http.Request) {
	// No form yet: store a fixed note so the insert path can be exercised.
	id, err := app.notes.Create("A note from the placeholder handler", "The form arrives in a later lesson.", 7)
	if err != nil {
		app.internalError(w, r, err)
		return
	}
	http.Redirect(w, r, fmt.Sprintf("/note/view/%d", id), http.StatusSeeOther)
}
