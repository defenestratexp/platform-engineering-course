package main

import (
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"time"

	"example.com/notebin/internal/models"
)

// noteJSON is the API's view of a note. It is its own type so the wire
// format doesn't change by accident when the model struct does.
type noteJSON struct {
	ID      int       `json:"id"`
	Title   string    `json:"title"`
	Body    string    `json:"body"`
	Created time.Time `json:"created"`
	Expires time.Time `json:"expires"`
}

// apiNote serves GET /api/notes/{id}: the note as JSON, or a JSON error. It
// needs no session, so it isn't wrapped in the page middleware.
func (app *site) apiNote(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.Atoi(r.PathValue("id"))
	if err != nil || id < 1 {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "note not found"})
		return
	}
	note, err := app.notes.ByID(id)
	if errors.Is(err, models.ErrNotFound) {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "note not found"})
		return
	} else if err != nil {
		app.log.Error("request failed", "err", err, "method", r.Method, "uri", r.URL.RequestURI())
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "internal error"})
		return
	}
	writeJSON(w, http.StatusOK, noteJSON{
		ID:      note.ID,
		Title:   note.Title,
		Body:    note.Body,
		Created: note.Created.UTC(),
		Expires: note.Expires.UTC(),
	})
}

// writeJSON encodes v before writing anything, so an encoding failure can
// still become a clean 500.
func writeJSON(w http.ResponseWriter, status int, v any) {
	b, err := json.Marshal(v)
	if err != nil {
		http.Error(w, http.StatusText(http.StatusInternalServerError), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	w.Write(append(b, '\n'))
}
