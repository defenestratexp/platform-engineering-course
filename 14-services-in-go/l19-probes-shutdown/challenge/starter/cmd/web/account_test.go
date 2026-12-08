package main

import (
	"net/http"
	"net/url"
	"testing"
)

func TestReturnAfterLogin(t *testing.T) {
	b := newBrowser(t, newTestApp(t).handler())
	res := b.get("/account")
	equal(t, "anonymous status", res.status, http.StatusSeeOther)

	login := b.get("/user/login")
	res = b.submit("/user/login", url.Values{
		"csrf_token": {csrfFrom(t, login.body)}, "email": {fakeEmail}, "password": {fakePassword},
	})
	equal(t, "login redirect", res.header.Get("Location"), "/account")

	res = b.get("/account")
	equal(t, "account status", res.status, http.StatusOK)
	contains(t, "account page", res.body, fakeEmail)
}

func TestChangePassword(t *testing.T) {
	b := newBrowser(t, newTestApp(t).handler())
	b.logIn()
	token := csrfFrom(t, b.get("/account/password").body)

	tests := []struct {
		name, current, next, confirm string
		status                       int
	}{
		{"valid", fakePassword, "a new password", "a new password", http.StatusSeeOther},
		{"wrong current", "nope", "a new password", "a new password", http.StatusUnprocessableEntity},
		{"too short", fakePassword, "short", "short", http.StatusUnprocessableEntity},
		{"mismatch", fakePassword, "a new password", "another one", http.StatusUnprocessableEntity},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			res := b.submit("/account/password", url.Values{
				"csrf_token": {token}, "current_password": {tt.current},
				"new_password": {tt.next}, "confirm_password": {tt.confirm},
			})
			equal(t, "status", res.status, tt.status)
		})
	}
}
