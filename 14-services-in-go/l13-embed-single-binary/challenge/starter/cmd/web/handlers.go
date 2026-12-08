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
	data := app.newPageData(r)
	data.Form = noteForm{Expires: 7}
	app.render(w, r, http.StatusOK, "create.html", data)
}

func (app *site) createNote(w http.ResponseWriter, r *http.Request) {
	if !app.parseForm(w, r) {
		return
	}
	form := readNoteForm(r)
	if !form.OK() {
		// 422: the request was well formed, but its content can't be accepted.
		data := app.newPageData(r)
		data.Form = form
		app.render(w, r, http.StatusUnprocessableEntity, "create.html", data)
		return
	}

	id, err := app.notes.Create(form.Title, form.Body, form.Expires)
	if err != nil {
		app.internalError(w, r, err)
		return
	}
	app.sessions.Put(r.Context(), sessFlash, "Note saved.")
	// 303 makes the browser GET the new page, so a reload doesn't re-POST.
	http.Redirect(w, r, fmt.Sprintf("/note/view/%d", id), http.StatusSeeOther)
}
