package collector

import (
	"context"
	"errors"
	"testing"
	"time"
)

func TestSuperviseRestartsAFailingWard(t *testing.T) {
	boom := errors.New("scrape target refused the connection")
	runs := 0
	var restarts []int
	p := Policy{Timeout: time.Second, MaxRestarts: 3, OnRestart: func(n int, _ error) { restarts = append(restarts, n) }}
	err := Supervise(context.Background(), p, func(ctx context.Context, pulse func()) error {
		runs++
		pulse()
		if runs < 3 {
			return boom
		}
		return nil
	})
	if err != nil {
		t.Fatalf("Supervise = %v; want nil once the ward finishes", err)
	}
	if runs != 3 || len(restarts) != 2 {
		t.Errorf("ward ran %d times with restarts %v; want 3 runs and restarts [1 2]", runs, restarts)
	}
}

func TestHedgeReturnsASuccess(t *testing.T) {
	v, i, err := Hedge(context.Background(), 3, 0, func(ctx context.Context, replica int) (string, error) {
		if replica == 1 {
			return "", errors.New("replica 1 is down")
		}
		return "ok", nil
	})
	if err != nil || v != "ok" || i == 1 {
		t.Fatalf("Hedge = %q, %d, %v; want \"ok\" from replica 0 or 2", v, i, err)
	}
}

func TestLimiterAllow(t *testing.T) {
	l := NewLimiter(Tier{Limit: 2, Per: time.Hour})
	got := []bool{l.Allow(), l.Allow(), l.Allow()}
	if !got[0] || !got[1] || got[2] {
		t.Errorf("Allow x3 with a limit of 2 per hour = %v; want [true true false]", got)
	}
}
