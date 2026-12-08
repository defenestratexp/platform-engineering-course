package main

import (
	"errors"
	"net/http"

	"example.com/notebin/internal/models"
	"example.com/notebin/internal/validator"
)

type signupForm struct {
	Name     string
	Email    string
	Password string
	validator.Problems
}

type loginForm struct {
	Email    string
	Password string
	validator.Problems
}

func (app *site) signupPage(w http.ResponseWriter, r *http.Request) {
	data := app.newPageData(r)
	data.Form = signupForm{}
	app.render(w, r, http.StatusOK, "signup.html", data)
}

func (app *site) signup(w http.ResponseWriter, r *http.Request) {
	if !app.parseForm(w, r) {
		return
	}
	f := signupForm{
		Name:     r.PostForm.Get("name"),
		Email:    r.PostForm.Get("email"),
		Password: r.PostForm.Get("password"),
	}
	f.Require(validator.Present(f.Name), "name", "Tell us your name.")
	f.Require(validator.Email(f.Email), "email", "Enter an email address like ann@example.com.")
	f.Require(validator.MinRunes(f.Password, 8), "password", "Use at least 8 characters.")
	// bcrypt only reads the first 72 bytes; refuse rather than silently ignore the rest.
	f.Require(len(f.Password) <= 72, "password", "Use at most 72 bytes.")

	if f.OK() {
		err := app.users.Create(f.Name, f.Email, f.Password)
		switch {
		case errors.Is(err, models.ErrEmailTaken):
			f.Require(false, "email", "That address already has an account.")
		case err != nil:
			app.internalError(w, r, err)
			return
		default:
			app.sessions.Put(r.Context(), sessFlash, "Account created. Please log in.")
			http.Redirect(w, r, "/user/login", http.StatusSeeOther)
			return
		}
	}

	f.Password = "" // never send a password back to the browser
	data := app.newPageData(r)
	data.Form = f
	app.render(w, r, http.StatusUnprocessableEntity, "signup.html", data)
}

func (app *site) loginPage(w http.ResponseWriter, r *http.Request) {
	data := app.newPageData(r)
	data.Form = loginForm{}
	app.render(w, r, http.StatusOK, "login.html", data)
}

func (app *site) login(w http.ResponseWriter, r *http.Request) {
	if !app.parseForm(w, r) {
		return
	}
	f := loginForm{
		Email:    r.PostForm.Get("email"),
		Password: r.PostForm.Get("password"),
	}
	f.Require(validator.Present(f.Email), "email", "Enter your email address.")
	f.Require(validator.Present(f.Password), "password", "Enter your password.")

	if f.OK() {
		id, err := app.users.Authenticate(f.Email, f.Password)
		switch {
		case errors.Is(err, models.ErrBadCredentials):
			// One message for both cases, so the form can't be used to find
			// out which addresses have accounts.
			f.AddGeneral("That email and password don't match an account.")
		case err != nil:
			app.internalError(w, r, err)
			return
		default:
			// A new session token on every privilege change defeats session
			// fixation: a token planted before login is useless after it.
			if err := app.sessions.RenewToken(r.Context()); err != nil {
				app.internalError(w, r, err)
				return
			}
			app.sessions.Put(r.Context(), sessUserID, id)
			dest := app.sessions.PopString(r.Context(), sessReturnTo)
			if !localPath(dest) {
				dest = "/note/create"
			}
			http.Redirect(w, r, dest, http.StatusSeeOther)
			return
		}
	}

	f.Password = ""
	data := app.newPageData(r)
	data.Form = f
	app.render(w, r, http.StatusUnprocessableEntity, "login.html", data)
}

func (app *site) logout(w http.ResponseWriter, r *http.Request) {
	if err := app.sessions.RenewToken(r.Context()); err != nil {
		app.internalError(w, r, err)
		return
	}
	app.sessions.Remove(r.Context(), sessUserID)
	app.sessions.Put(r.Context(), sessFlash, "You have logged out.")
	http.Redirect(w, r, "/", http.StatusSeeOther)
}
