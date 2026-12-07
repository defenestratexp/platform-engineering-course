package span

import (
	"errors"
	"testing"
	"time"
)

const day = 24 * time.Hour

func TestParseValid(t *testing.T) {
	tests := []struct {
		in   string
		want time.Duration
	}{
		{"0s", 0},
		{"45s", 45 * time.Second},
		{"90m", 90 * time.Minute},
		{"36h", 36 * time.Hour},
		{"2d", 2 * day},
		{"1w", 7 * day},
		{"1w2d", 9 * day},
		{"1d12h", 36 * time.Hour},
		{"2h30m15s", 2*time.Hour + 30*time.Minute + 15*time.Second},
		{"1w1d1h1m1s", 8*day + time.Hour + time.Minute + time.Second},
	}
	for _, tt := range tests {
		t.Run(tt.in, func(t *testing.T) {
			got, err := Parse(tt.in)
			if err != nil {
				t.Fatalf("Parse(%q) error: %v", tt.in, err)
			}
			if got != tt.want {
				t.Errorf("Parse(%q) = %v, want %v", tt.in, got, tt.want)
			}
		})
	}
}

func TestParseInvalid(t *testing.T) {
	for _, in := range []string{
		"",      // empty
		"10",    // no unit
		"d",     // no number
		"5y",    // unknown unit
		"1.5h",  // fractions are not allowed
		"-3d",   // no signs
		"1h1d",  // units must go from largest to smallest
		"2d 4h", // no spaces
	} {
		t.Run(in, func(t *testing.T) {
			got, err := Parse(in)
			if err == nil {
				t.Fatalf("Parse(%q) = %v, want an error", in, got)
			}
			if !errors.Is(err, ErrInvalid) {
				t.Errorf("Parse(%q) error %v does not wrap ErrInvalid", in, err)
			}
		})
	}
}

func TestFormat(t *testing.T) {
	tests := []struct {
		in   time.Duration
		want string
	}{
		{0, "0s"},
		{45 * time.Second, "45s"},
		{90 * time.Minute, "1h30m"},
		{9 * day, "1w2d"},
		{36 * time.Hour, "1d12h"},
		{3601 * time.Second, "1h1s"},
	}
	for _, tt := range tests {
		if got := Format(tt.in); got != tt.want {
			t.Errorf("Format(%v) = %q, want %q", tt.in, got, tt.want)
		}
	}
}
