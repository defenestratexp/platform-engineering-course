package retry

import (
	"context"
	"errors"
	"testing"
	"time"
)

func TestDelays(t *testing.T) {
	p := Policy{Attempts: 5, Base: 100 * time.Millisecond, Max: 300 * time.Millisecond}
	got := p.Delays()
	want := []time.Duration{100 * time.Millisecond, 200 * time.Millisecond, 300 * time.Millisecond, 300 * time.Millisecond}
	if len(got) != len(want) {
		t.Fatalf("Delays() = %v, want %v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("Delays() = %v, want %v", got, want)
		}
	}
}

func TestDoGivesUp(t *testing.T) {
	calls := 0
	boom := errors.New("boom")
	err := Policy{Attempts: 3, Base: time.Millisecond, Max: time.Millisecond}.Do(context.Background(),
		func(context.Context) error { calls++; return boom })
	if !errors.Is(err, boom) || calls != 3 {
		t.Fatalf("Do = %v after %d calls, want boom after 3", err, calls)
	}
}
