package main

import (
	"context"
	"net/http"
)

// ctxKey is unexported, so no other package can build a key that collides
// with ours, even one spelled the same.
type ctxKey int

const ctxAuthenticated ctxKey = iota

// authenticate checks once per request whether the session's user still
// exists, and records the answer in the request context for everything
// downstream. It must run after the session is loaded.
func (app *site) authenticate(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		id := app.sessions.GetInt(r.Context(), sessUserID)
		if id == 0 {
			next.ServeHTTP(w, r)
			return
		}
		ok, err := app.users.Exists(id)
		if err != nil {
			app.internalError(w, r, err)
			return
		}
		if ok {
			// WithContext returns a shallow copy; the original request is
			// never changed, so pass the copy on.
			r = r.WithContext(context.WithValue(r.Context(), ctxAuthenticated, true))
		}
		next.ServeHTTP(w, r)
	})
}

// isAuthenticated reads the answer authenticate stored. A missing or wrong
// type value means "no".
func (app *site) isAuthenticated(r *http.Request) bool {
	ok, _ := r.Context().Value(ctxAuthenticated).(bool)
	return ok
}
