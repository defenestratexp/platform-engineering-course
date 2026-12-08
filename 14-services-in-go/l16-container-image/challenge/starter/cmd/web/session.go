package main

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"net/http"
	"strings"
)

// Keys the app stores in the session.
const (
	sessUserID = "userID"
	sessFlash  = "flash"
	sessCSRF   = "csrfToken"
	// Where to send the user after they log in.
	sessReturnTo = "returnTo"
)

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
			// Remember the page they wanted. Only our own request path is
			// stored, and only for GETs, so it can't be pointed elsewhere.
			if r.Method == http.MethodGet {
				app.sessions.Put(r.Context(), sessReturnTo, r.URL.RequestURI())
			}
			http.Redirect(w, r, "/user/login", http.StatusSeeOther)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}

// localPath reports whether p is a path on this site. "//host/x" and
// "/\\host/x" are treated by browsers as links to another host.
func localPath(p string) bool {
	return strings.HasPrefix(p, "/") && !strings.HasPrefix(p, "//") && !strings.HasPrefix(p, "/\\")
}
