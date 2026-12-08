package main

import (
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

func TestPing(t *testing.T) {
	rr := httptest.NewRecorder()
	r := httptest.NewRequest(http.MethodGet, "/ping", nil)
	ping(rr, r)

	equal(t, "status", rr.Code, http.StatusOK)
	equal(t, "body", strings.TrimSpace(rr.Body.String()), "pong")
}

func TestPingEndToEnd(t *testing.T) {
	b := newBrowser(t, newTestApp(t).handler())
	res := b.get("/ping")
	equal(t, "status", res.status, http.StatusOK)
	equal(t, "body", res.body, "pong")
	if c := res.header.Get("Set-Cookie"); c != "" {
		t.Errorf("/ping set a cookie: %s", c)
	}
}

func TestSecurityHeaders(t *testing.T) {
	next := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte("next"))
	})
	rr := httptest.NewRecorder()
	securityHeaders(next).ServeHTTP(rr, httptest.NewRequest(http.MethodGet, "/", nil))

	want := map[string]string{
		"Referrer-Policy":        "strict-origin-when-cross-origin",
		"X-Content-Type-Options": "nosniff",
		"X-Frame-Options":        "deny",
		"X-XSS-Protection":       "0",
	}
	for h, v := range want {
		t.Run(h, func(t *testing.T) { equal(t, h, rr.Header().Get(h), v) })
	}
	contains(t, "CSP", rr.Header().Get("Content-Security-Policy"), "default-src 'self'")
	equal(t, "next handler ran", rr.Body.String(), "next")
}

func TestRecoverPanics(t *testing.T) {
	app := newTestApp(t)
	boom := http.HandlerFunc(func(http.ResponseWriter, *http.Request) { panic("boom") })
	rr := httptest.NewRecorder()
	app.recoverPanics(boom).ServeHTTP(rr, httptest.NewRequest(http.MethodGet, "/", nil))

	equal(t, "status", rr.Code, http.StatusInternalServerError)
	equal(t, "Connection", rr.Header().Get("Connection"), "close")
}

func TestHome(t *testing.T) {
	b := newBrowser(t, newTestApp(t).handler())
	res := b.get("/")
	equal(t, "status", res.status, http.StatusOK)
	contains(t, "body", res.body, knownNote.Title)
	contains(t, "body", res.body, "/note/view/1")
}

func TestShowNote(t *testing.T) {
	b := newBrowser(t, newTestApp(t).handler())
	tests := []struct {
		name   string
		path   string
		status int
		body   string
	}{
		{"existing note", "/note/view/1", http.StatusOK, knownNote.Title},
		{"missing note", "/note/view/2", http.StatusNotFound, ""},
		{"negative id", "/note/view/-1", http.StatusNotFound, ""},
		{"zero id", "/note/view/0", http.StatusNotFound, ""},
		{"decimal id", "/note/view/1.5", http.StatusNotFound, ""},
		{"text id", "/note/view/one", http.StatusNotFound, ""},
		{"empty id", "/note/view/", http.StatusNotFound, ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			res := b.get(tt.path)
			equal(t, "status", res.status, tt.status)
			if tt.body != "" {
				contains(t, "body", res.body, tt.body)
			}
		})
	}
}

func TestSignup(t *testing.T) {
	b := newBrowser(t, newTestApp(t).handler())
	token := csrfFrom(t, b.get("/user/signup").body)

	tests := []struct {
		name     string
		token    string
		userName string
		email    string
		password string
		status   int
	}{
		{"valid", token, "Kim", "new@example.com", "long enough", http.StatusSeeOther},
		{"wrong token", "not-the-token", "Kim", "new@example.com", "long enough", http.StatusBadRequest},
		{"no token", "", "Kim", "new@example.com", "long enough", http.StatusBadRequest},
		{"empty name", token, "", "new@example.com", "long enough", http.StatusUnprocessableEntity},
		{"bad email", token, "Kim", "new@example", "long enough", http.StatusUnprocessableEntity},
		{"short password", token, "Kim", "new@example.com", "short", http.StatusUnprocessableEntity},
		{"taken email", token, "Kim", takenEmail, "long enough", http.StatusUnprocessableEntity},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			form := url.Values{"name": {tt.userName}, "email": {tt.email}, "password": {tt.password}}
			if tt.token != "" {
				form.Set("csrf_token", tt.token)
			}
			res := b.submit("/user/signup", form)
			equal(t, "status", res.status, tt.status)
			if tt.status == http.StatusUnprocessableEntity {
				contains(t, "body", res.body, "<form")
			}
		})
	}
}

func TestLogin(t *testing.T) {
	b := newBrowser(t, newTestApp(t).handler())
	token := csrfFrom(t, b.get("/user/login").body)

	res := b.submit("/user/login", url.Values{"csrf_token": {token}, "email": {fakeEmail}, "password": {"wrong"}})
	equal(t, "wrong password status", res.status, http.StatusUnprocessableEntity)
	contains(t, "wrong password body", res.body, "don&#39;t match")

	b.logIn()
	res = b.get("/")
	contains(t, "nav after login", res.body, "Log out")
}

func TestCreatePage(t *testing.T) {
	t.Run("anonymous", func(t *testing.T) {
		b := newBrowser(t, newTestApp(t).handler())
		res := b.get("/note/create")
		equal(t, "status", res.status, http.StatusSeeOther)
		equal(t, "Location", res.header.Get("Location"), "/user/login")
	})
	t.Run("logged in", func(t *testing.T) {
		b := newBrowser(t, newTestApp(t).handler())
		b.logIn()
		res := b.get("/note/create")
		equal(t, "status", res.status, http.StatusOK)
		equal(t, "Cache-Control", res.header.Get("Cache-Control"), "no-store")
		contains(t, "body", res.body, `name="title"`)
	})
}

func TestCreateNote(t *testing.T) {
	b := newBrowser(t, newTestApp(t).handler())
	b.logIn()
	token := csrfFrom(t, b.get("/note/create").body)

	tests := []struct {
		name    string
		title   string
		body    string
		expires string
		status  int
	}{
		{"valid", "Title", "Body", "7", http.StatusSeeOther},
		{"no title", "", "Body", "7", http.StatusUnprocessableEntity},
		{"title too long", strings.Repeat("x", 101), "Body", "7", http.StatusUnprocessableEntity},
		{"no body", "Title", " ", "7", http.StatusUnprocessableEntity},
		{"bad expiry", "Title", "Body", "3", http.StatusUnprocessableEntity},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			res := b.submit("/note/create", url.Values{
				"csrf_token": {token}, "title": {tt.title}, "body": {tt.body}, "expires": {tt.expires},
			})
			equal(t, "status", res.status, tt.status)
			if tt.status == http.StatusSeeOther {
				equal(t, "Location", res.header.Get("Location"), "/note/view/2")
			}
		})
	}
}

func TestLogout(t *testing.T) {
	b := newBrowser(t, newTestApp(t).handler())
	b.logIn()
	token := csrfFrom(t, b.get("/").body)
	res := b.submit("/user/logout", url.Values{"csrf_token": {token}})
	equal(t, "status", res.status, http.StatusSeeOther)
	res = b.get("/note/create")
	equal(t, "create after logout", res.status, http.StatusSeeOther)
}
