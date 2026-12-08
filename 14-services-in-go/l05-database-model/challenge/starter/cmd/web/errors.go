package main

import "net/http"

// internalError is for failures that are the server's fault. The details go
// to the log, where an operator can read them; the client learns only that
// something went wrong.
func (app *site) internalError(w http.ResponseWriter, r *http.Request, err error) {
	app.log.Error("request failed",
		"err", err,
		"method", r.Method,
		"uri", r.URL.RequestURI(),
	)
	http.Error(w, http.StatusText(http.StatusInternalServerError), http.StatusInternalServerError)
}

// clientFault answers a request the client got wrong, with the standard text
// for the status code.
func (app *site) clientFault(w http.ResponseWriter, status int) {
	http.Error(w, http.StatusText(status), status)
}
