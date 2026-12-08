package main

import (
	"encoding/json"
	"net/http"
	"testing"
)

func TestAPINote(t *testing.T) {
	b := newBrowser(t, newTestApp(t).handler())
	tests := []struct {
		name   string
		path   string
		status int
	}{
		{"existing", "/api/notes/1", http.StatusOK},
		{"missing", "/api/notes/2", http.StatusNotFound},
		{"bad id", "/api/notes/x", http.StatusNotFound},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			res := b.get(tt.path)
			equal(t, "status", res.status, tt.status)
			equal(t, "Content-Type", res.header.Get("Content-Type"), "application/json")
			var got map[string]any
			if err := json.Unmarshal([]byte(res.body), &got); err != nil {
				t.Fatalf("body is not JSON: %v", err)
			}
			if tt.status == http.StatusOK {
				equal(t, "title", got["title"], any(knownNote.Title))
				equal(t, "created", got["created"], any("2026-03-14T09:30:00Z"))
			} else if _, ok := got["error"]; !ok {
				t.Error("error response has no \"error\" field")
			}
		})
	}
}
