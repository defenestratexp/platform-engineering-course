// Package assets holds the files compiled into the notebin binary: page
// templates and public static files. TLS material is deliberately not here.
package assets

import "embed"

// Files is rooted at this directory, so paths look like
// "templates/layout.html" and "static/css/main.css".
//
//go:embed templates static
var Files embed.FS
