package sweep

import (
	"errors"
	"fmt"
	"testing"
	"time"
)

func TestPrefixed(t *testing.T) {
	var got string
	logf := Prefixed("web: ", func(format string, args ...any) { got = fmt.Sprintf(format, args...) })
	logf("%d of %d up", 3, 4)
	if got != "web: 3 of 4 up" {
		t.Errorf("Prefixed logged %q, want %q", got, "web: 3 of 4 up")
	}
}

func TestTimedMeasuresTheWork(t *testing.T) {
	var msg string
	Timed("rotate", func(format string, args ...any) { msg = fmt.Sprintf(format, args...) }, func() error {
		time.Sleep(20 * time.Millisecond)
		return nil
	})
	if msg == "rotate took 0s" || len(msg) < len("rotate took 20ms") {
		t.Errorf("Timed logged %q; fn slept 20ms", msg)
	}
}

func TestApplyRollsBack(t *testing.T) {
	undone := false
	err := Apply([]Step{
		{Name: "drain", Do: func() error { return nil }, Undo: func() { undone = true }},
		{Name: "upgrade", Do: func() error { return errors.New("disk full") }},
	})
	if err == nil || !undone {
		t.Errorf("Apply: err = %v, drain undone = %v; want an error and drain undone", err, undone)
	}
}

func TestBackoffIndependent(t *testing.T) {
	a := NewBackoff(time.Second, time.Minute)
	a()
	a()
	b := NewBackoff(time.Second, time.Minute)
	if got := b(); got != time.Second {
		t.Errorf("first delay of a new backoff = %v, want 1s", got)
	}
}

func TestNewPolicyDefaults(t *testing.T) {
	p := NewPolicy(Options{})
	if p.Attempts != 3 {
		t.Errorf("NewPolicy(Options{}).Attempts = %d, want 3", p.Attempts)
	}
}
