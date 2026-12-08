package main

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"net/http"
)

// Keys the app stores in the session.
const (
	sessUserID = "userID"
	sessFlash  = "flash"
	sessCSRF   = "csrfToken"
)

// isAuthenticated reports whether the request's session belongs to a
// logged-in user.
func (app *site) isAuthenticated(r *http.Request) bool {
	return app.sessions.Exists(r.Context(), sessUserID)
}

// csrfToken returns the session's anti-forgery token, creating one the
// first time. Every form carries it in a hidden field.
func (app *site) csrfToken(r *http.Request) string {
	tok := app.sessions.GetString(r.Context(), sessCSRF)
	if tok == "" {
		tok = base64.RawURLEncoding.EncodeToString(randomBytes(32))
		app.sessions.Put(r.Context(), sessCSRF, tok)
	}
	return tok
}

func randomBytes(n int) []byte {
	b := make([]byte, n)
	rand.Read(b) // never returns an error; it crashes the program instead
	return b
}

// checkCSRF rejects any state-changing request whose form doesn't carry the
// session's token. A forged cross-site form can't know the token, because the
// attacker's page can't read ours. It must run after the session is loaded.
func (app *site) checkCSRF(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodGet, http.MethodHead, http.MethodOptions:
			next.ServeHTTP(w, r)
			return
		}
		if !app.parseForm(w, r) {
			return
		}
		want := app.sessions.GetString(r.Context(), sessCSRF)
		got := r.PostForm.Get("csrf_token")
		if want == "" || subtle.ConstantTimeCompare([]byte(want), []byte(got)) != 1 {
			app.clientFault(w, http.StatusBadRequest)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// requireLogin sends anonymous visitors to the login page, and stops
// browsers and proxies from caching pages meant for one user.
func (app *site) requireLogin(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !app.isAuthenticated(r) {
			http.Redirect(w, r, "/user/login", http.StatusSeeOther)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}
