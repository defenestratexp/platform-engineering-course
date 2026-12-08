// Package models is notebin's data layer: SQL lives here and nowhere else.
package models

import "errors"

var (
	// ErrNotFound means the row asked for does not exist, or has expired.
	// Handlers test for it with errors.Is and never see database/sql's own
	// errors.
	ErrNotFound = errors.New("models: no matching record")

	// ErrBadCredentials means the email is unknown or the password is
	// wrong. Callers can't tell which, on purpose.
	ErrBadCredentials = errors.New("models: invalid credentials")

	// ErrEmailTaken means an account already uses the address.
	ErrEmailTaken = errors.New("models: duplicate email")
)
