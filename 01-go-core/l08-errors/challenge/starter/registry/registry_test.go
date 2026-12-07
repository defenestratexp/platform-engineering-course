package registry_test

import (
	"context"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"

	"example.com/rollout/registry"
)

// fakeDoer answers every request with the same status code and headers.
type fakeDoer struct {
	status int
	header http.Header
}

func (f fakeDoer) Do(req *http.Request) (*http.Response, error) {
	h := f.header
	if h == nil {
		h = http.Header{}
	}
	return &http.Response{
		StatusCode: f.status,
		Header:     h,
		Body:       io.NopCloser(strings.NewReader("")),
		Request:    req,
	}, nil
}

func TestResolveOK(t *testing.T) {
	h := http.Header{}
	h.Set("Docker-Content-Digest", "sha256:abc")
	c := &registry.Client{BaseURL: "https://registry.example.com", HTTP: fakeDoer{status: 200, header: h}}
	got, err := c.Resolve(context.Background(), "web", "1.4.2")
	if err != nil || got != "sha256:abc" {
		t.Fatalf("Resolve = %q, %v; want sha256:abc, nil", got, err)
	}
}

func TestResolveNotFoundIsErrNotFound(t *testing.T) {
	c := &registry.Client{BaseURL: "https://registry.example.com", HTTP: fakeDoer{status: 404}}
	_, err := c.Resolve(context.Background(), "web", "9.9.9")
	if !errors.Is(err, registry.ErrNotFound) {
		t.Fatalf("Resolve on a 404 returned %v; want an error that wraps registry.ErrNotFound", err)
	}
}
