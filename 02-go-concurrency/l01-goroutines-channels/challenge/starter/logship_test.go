package logship

import (
	"strings"
	"sync"
	"testing"
	"time"
)

func TestRunSmall(t *testing.T) {
	input := strings.Join([]string{
		"2026-03-01T10:00:00Z INFO deploy started",
		"not a log line",
		"",
		"2026-03-01T10:00:02Z ERROR pod  crashloop  backoff",
	}, "\n")

	var mu sync.Mutex
	var got []Entry
	sink := func(b []Entry) error {
		mu.Lock()
		defer mu.Unlock()
		got = append(got, b...)
		return nil
	}
	st, err := Run(strings.NewReader(input), Config{Parsers: 1, Workers: 1, BatchSize: 10, MaxWait: time.Second}, sink)
	if err != nil {
		t.Fatalf("Run: %v", err)
	}
	if st.Shipped != 2 || st.Malformed != 1 {
		t.Errorf("Stats = %+v, want Shipped 2, Malformed 1", st)
	}
	if len(got) != 2 || got[1].Msg != "pod  crashloop  backoff" {
		t.Errorf("sink got %+v", got)
	}
}

func TestParseLine(t *testing.T) {
	for _, tt := range []struct {
		in string
		ok bool
	}{
		{"2026-03-01T10:00:00Z WARN disk 91%", true},
		{"2026-03-01T10:00:00Z INFO", true},
		{"2026-03-01T10:00:00Z TRACE noisy", false},
		{"yesterday INFO hi", false},
		{"", false},
	} {
		if _, ok := ParseLine(tt.in); ok != tt.ok {
			t.Errorf("ParseLine(%q) ok = %v, want %v", tt.in, ok, tt.ok)
		}
	}
}
