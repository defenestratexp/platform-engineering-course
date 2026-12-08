package main

import (
	"html/template"
	"path/filepath"
	"time"

	"example.com/notebin/internal/models"
)

// pageData is the single value every page template receives. Fields a page
// doesn't use stay at their zero values.
type pageData struct {
	Year  int
	Note  models.Note
	Notes []models.Note
	Form  any
	Flash string
	// For the nav and every form.
	IsAuthenticated bool
	CSRFToken       string
}

// friendlyTime renders a time for people, always in UTC so every reader sees
// the same text. The zero time means "no date" and renders as nothing.
func friendlyTime(t time.Time) string {
	if t.IsZero() {
		return ""
	}
	return t.UTC().Format("2 Jan 2006, 15:04 UTC")
}

// templateFuncs must be registered before parsing: the parser rejects a call
// to a function it hasn't been told about.
var templateFuncs = template.FuncMap{
	"friendlyTime": friendlyTime,
}

// loadTemplates parses every page once, each together with the layout and
// partials, and returns them keyed by page file name ("home.html").
func loadTemplates(dir string) (map[string]*template.Template, error) {
	pages, err := filepath.Glob(filepath.Join(dir, "pages", "*.html"))
	if err != nil {
		return nil, err
	}
	partials, err := filepath.Glob(filepath.Join(dir, "partials", "*.html"))
	if err != nil {
		return nil, err
	}

	cache := make(map[string]*template.Template, len(pages))
	for _, page := range pages {
		files := append([]string{filepath.Join(dir, "layout.html")}, partials...)
		files = append(files, page)
		ts, err := template.New(filepath.Base(page)).Funcs(templateFuncs).ParseFiles(files...)
		if err != nil {
			return nil, err
		}
		cache[filepath.Base(page)] = ts
	}
	return cache, nil
}
