package main

import (
	"net/http"
	"strconv"

	"example.com/notebin/internal/validator"
)

// maxFormBytes caps a form body. Larger requests fail to parse with a 400
// rather than tying up memory.
const maxFormBytes = 64 << 10

// parseForm reads a POSTed form. A body that can't be parsed (bad encoding,
// too large) is the client's fault.
func (app *site) parseForm(w http.ResponseWriter, r *http.Request) bool {
	r.Body = http.MaxBytesReader(w, r.Body, maxFormBytes)
	if err := r.ParseForm(); err != nil {
		app.clientFault(w, http.StatusBadRequest)
		return false
	}
	return true
}

// noteForm is the create form: what the user typed, plus any problems, so
// the page can be shown again with both.
type noteForm struct {
	Title   string
	Body    string
	Expires int
	validator.Problems
}

func readNoteForm(r *http.Request) noteForm {
	f := noteForm{
		Title: r.PostForm.Get("title"),
		Body:  r.PostForm.Get("body"),
	}
	days, err := strconv.Atoi(r.PostForm.Get("expires"))
	f.Expires = days

	f.Require(validator.Present(f.Title), "title", "Give the note a title.")
	f.Require(validator.MaxRunes(f.Title, 100), "title", "Keep the title to 100 characters or fewer.")
	f.Require(validator.Present(f.Body), "body", "The note needs some text.")
	f.Require(err == nil && validator.In(days, 1, 7, 365), "expires", "Choose 1, 7 or 365 days.")
	return f
}
