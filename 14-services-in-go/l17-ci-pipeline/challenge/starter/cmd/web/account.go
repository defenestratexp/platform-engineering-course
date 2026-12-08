package main

import (
	"errors"
	"net/http"

	"example.com/notebin/internal/models"
	"example.com/notebin/internal/validator"
)

func (app *site) account(w http.ResponseWriter, r *http.Request) {
	user, err := app.users.ByID(app.sessions.GetInt(r.Context(), sessUserID))
	if errors.Is(err, models.ErrNotFound) {
		http.Redirect(w, r, "/user/login", http.StatusSeeOther)
		return
	} else if err != nil {
		app.internalError(w, r, err)
		return
	}
	data := app.newPageData(r)
	data.User = user
	app.render(w, r, http.StatusOK, "account.html", data)
}

type passwordForm struct {
	validator.Problems
}

func (app *site) passwordPage(w http.ResponseWriter, r *http.Request) {
	data := app.newPageData(r)
	data.Form = passwordForm{}
	app.render(w, r, http.StatusOK, "password.html", data)
}

func (app *site) changePassword(w http.ResponseWriter, r *http.Request) {
	if !app.parseForm(w, r) {
		return
	}
	current := r.PostForm.Get("current_password")
	next := r.PostForm.Get("new_password")
	confirm := r.PostForm.Get("confirm_password")

	var f passwordForm
	f.Require(validator.Present(current), "current_password", "Enter your current password.")
	f.Require(validator.MinRunes(next, 8), "new_password", "Use at least 8 characters.")
	f.Require(len(next) <= 72, "new_password", "Use at most 72 bytes.")
	f.Require(next == confirm, "confirm_password", "The two new passwords don't match.")

	if f.OK() {
		err := app.users.ChangePassword(app.sessions.GetInt(r.Context(), sessUserID), current, next)
		switch {
		case errors.Is(err, models.ErrBadCredentials):
			f.Require(false, "current_password", "That isn't your current password.")
		case err != nil:
			app.internalError(w, r, err)
			return
		default:
			app.sessions.Put(r.Context(), sessFlash, "Your password has been changed.")
			http.Redirect(w, r, "/account", http.StatusSeeOther)
			return
		}
	}

	data := app.newPageData(r)
	data.Form = f
	app.render(w, r, http.StatusUnprocessableEntity, "password.html", data)
}
