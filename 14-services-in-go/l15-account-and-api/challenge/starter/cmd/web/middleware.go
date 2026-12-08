package main

import (
	"fmt"
	"net/http"
)

// A middleware takes the next handler and returns a handler that does some
// work before and/or after calling it.

// securityHeaders sets the browser-hardening headers on every response,
// before anything downstream has a chance to write.
func securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'")
		h.Set("Referrer-Policy", "strict-origin-when-cross-origin")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "deny")
		// 0 turns off the legacy XSS auditor, which could itself be abused;
		// the CSP above is the real defence.
		h.Set("X-XSS-Protection", "0")
		next.ServeHTTP(w, r)
	})
}

// logRequests writes one line per request.
func (app *site) logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		app.log.Info("request",
			"remote", r.RemoteAddr,
			"proto", r.Proto,
			"method", r.Method,
			"uri", r.URL.RequestURI(),
		)
		next.ServeHTTP(w, r)
	})
}

// recoverPanics turns a panic anywhere below it into a logged 500. It only
// sees panics on the request's own goroutine.
func (app *site) recoverPanics(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if v := recover(); v != nil {
				// Tell net/http to close the connection once this response is sent.
				w.Header().Set("Connection", "close")
				app.internalError(w, r, fmt.Errorf("panic: %v", v))
			}
		}()
		next.ServeHTTP(w, r)
	})
}

// chain applies middleware so that the first one listed is the outermost:
// chain(h, a, b) == a(b(h)).
func chain(h http.Handler, mw ...func(http.Handler) http.Handler) http.Handler {
	for i := len(mw) - 1; i >= 0; i-- {
		h = mw[i](h)
	}
	return h
}
