// Package models is notebin's data layer: SQL lives here and nowhere else.
package models

import "errors"

// ErrNotFound means the row asked for does not exist, or has expired. Handlers
// test for it with errors.Is and never see database/sql's own errors.
var ErrNotFound = errors.New("models: no matching record")
