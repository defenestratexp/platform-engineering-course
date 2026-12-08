package validator

import "testing"

func TestRunes(t *testing.T) {
	tests := []struct {
		name     string
		s        string
		n        int
		max, min bool
	}{
		{"ascii under", "abc", 4, true, false},
		{"ascii exact", "abcd", 4, true, true},
		{"emoji counts as one", "🐹🐹🐹", 3, true, true},
		{"over", "abcde", 4, false, true},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := MaxRunes(tt.s, tt.n); got != tt.max {
				t.Errorf("MaxRunes(%q, %d) = %v", tt.s, tt.n, got)
			}
			if got := MinRunes(tt.s, tt.n); got != tt.min {
				t.Errorf("MinRunes(%q, %d) = %v", tt.s, tt.n, got)
			}
		})
	}
}

func TestEmail(t *testing.T) {
	tests := map[string]bool{
		"ann@example.com":         true,
		"ann.lee+tag@example.org": true,
		"ann@example":             false,
		"ann example.com":         false,
		"Ann <ann@example.com>":   false,
		"":                        false,
	}
	for in, want := range tests {
		t.Run(in, func(t *testing.T) {
			if got := Email(in); got != want {
				t.Errorf("Email(%q) = %v, want %v", in, got, want)
			}
		})
	}
}

func TestProblems(t *testing.T) {
	var p Problems
	if !p.OK() {
		t.Fatal("zero Problems is not OK")
	}
	p.Require(true, "a", "never recorded")
	p.Require(false, "b", "first")
	p.Require(false, "b", "second")
	if p.OK() {
		t.Fatal("Problems with a field error is OK")
	}
	if got := p.Fields["b"]; got != "first" {
		t.Errorf("field b = %q, want the first message", got)
	}
	if _, ok := p.Fields["a"]; ok {
		t.Error("a passing check recorded a problem")
	}
	if !In(7, 1, 7, 365) || In(3, 1, 7, 365) {
		t.Error("In gives the wrong answer")
	}
	if Present("  \t") || !Present(" x ") {
		t.Error("Present gives the wrong answer")
	}
}
