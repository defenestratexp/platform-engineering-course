package main

import (
	"html"
	"io"
	"log/slog"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"net/url"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/alexedwards/scs/v2"

	"example.com/notebin/assets"
)

// newTestApp wires the real handlers to fakes. Sessions use scs's default
// in-memory store, so no database is involved.
func newTestApp(t *testing.T) *site {
	t.Helper()
	pages, err := loadTemplates(assets.Files)
	if err != nil {
		t.Fatal(err)
	}
	sessions := scs.New()
	sessions.Lifetime = time.Hour
	sessions.Cookie.Secure = true
	return &site{
		log:      slog.New(slog.DiscardHandler),
		notes:    fakeNotes{},
		users:    fakeUsers{},
		pages:    pages,
		sessions: sessions,
	}
}

// browser drives a handler the way a person with a web browser would: over
// TLS, keeping cookies between requests. It reports redirects instead of
// following them, so tests can check where they point.
type browser struct {
	t      *testing.T
	base   string
	client *http.Client
}

func newBrowser(t *testing.T, h http.Handler) *browser {
	t.Helper()
	srv := httptest.NewTLSServer(h)
	t.Cleanup(srv.Close)

	jar, err := cookiejar.New(nil)
	if err != nil {
		t.Fatal(err)
	}
	client := srv.Client()
	client.Jar = jar
	client.CheckRedirect = func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}
	return &browser{t: t, base: srv.URL, client: client}
}

// page is what came back from one request.
type page struct {
	status int
	header http.Header
	body   string
}

func (b *browser) get(path string) page {
	b.t.Helper()
	return b.do(b.client.Get(b.base + path))
}

// submit POSTs a form, as a browser does when a form's button is pressed.
func (b *browser) submit(path string, fields url.Values) page {
	b.t.Helper()
	return b.do(b.client.PostForm(b.base+path, fields))
}

func (b *browser) do(res *http.Response, err error) page {
	b.t.Helper()
	if err != nil {
		b.t.Fatal(err)
	}
	defer res.Body.Close()
	body, err := io.ReadAll(res.Body)
	if err != nil {
		b.t.Fatal(err)
	}
	return page{res.StatusCode, res.Header, string(body)}
}

var csrfField = regexp.MustCompile(`name="csrf_token" value="([^"]+)"`)

// csrfFrom pulls the hidden token out of a page. html/template escapes some
// characters in attribute values, so unescape it.
func csrfFrom(t *testing.T, body string) string {
	t.Helper()
	m := csrfField.FindStringSubmatch(body)
	if m == nil {
		t.Fatal("no csrf_token field in the page")
	}
	return html.UnescapeString(m[1])
}

// logIn signs in as the fake user through the real login form.
func (b *browser) logIn() {
	b.t.Helper()
	form := b.get("/user/login")
	res := b.submit("/user/login", url.Values{
		"csrf_token": {csrfFrom(b.t, form.body)},
		"email":      {fakeEmail},
		"password":   {fakePassword},
	})
	if res.status != http.StatusSeeOther {
		b.t.Fatalf("log in: status %d, want 303", res.status)
	}
}

func equal[T comparable](t *testing.T, what string, got, want T) {
	t.Helper()
	if got != want {
		t.Errorf("%s: got %v, want %v", what, got, want)
	}
}

func contains(t *testing.T, what, s, sub string) {
	t.Helper()
	if !strings.Contains(s, sub) {
		t.Errorf("%s: %q not found", what, sub)
	}
}
