// Package validator collects per-field problems with submitted input.
package validator

import (
	"net/mail"
	"slices"
	"strings"
	"unicode/utf8"
)

// Problems maps a form field name to the message shown next to it. The zero
// value is ready to use. Embed it in a form struct.
type Problems struct {
	Fields map[string]string
	// General holds problems that aren't about one field ("wrong email or
	// password").
	General []string
}

// OK reports whether nothing has been recorded.
func (p *Problems) OK() bool {
	return len(p.Fields) == 0 && len(p.General) == 0
}

// Require records msg against field unless cond holds. The first problem
// recorded for a field wins.
func (p *Problems) Require(cond bool, field, msg string) {
	if cond {
		return
	}
	if p.Fields == nil {
		p.Fields = make(map[string]string)
	}
	if _, seen := p.Fields[field]; !seen {
		p.Fields[field] = msg
	}
}

// AddGeneral records a problem that isn't tied to one field.
func (p *Problems) AddGeneral(msg string) {
	p.General = append(p.General, msg)
}

// Present reports whether s has something other than white space in it.
func Present(s string) bool {
	return strings.TrimSpace(s) != ""
}

// MaxRunes reports whether s is at most n characters long. Characters, not
// bytes: "🐹" is one character and four bytes.
func MaxRunes(s string, n int) bool {
	return utf8.RuneCountInString(s) <= n
}

// MinRunes reports whether s is at least n characters long.
func MinRunes(s string, n int) bool {
	return utf8.RuneCountInString(s) >= n
}

// In reports whether v is one of the allowed values.
func In[T comparable](v T, allowed ...T) bool {
	return slices.Contains(allowed, v)
}

// Email reports whether s is a single bare address such as a@example.com.
// It rejects display-name forms like "Ann <a@example.com>".
func Email(s string) bool {
	a, err := mail.ParseAddress(s)
	return err == nil && a.Address == s && strings.Contains(s[strings.LastIndex(s, "@")+1:], ".")
}
