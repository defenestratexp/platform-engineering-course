package cache

import (
	"errors"
	"testing"
	"time"
)

type fakeClock struct{ t time.Time }

func (f *fakeClock) now() time.Time { return f.t }

func TestGetCachesUntilTTL(t *testing.T) {
	clk := &fakeClock{t: time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)}
	loads := 0
	c := NewWithClock(time.Minute, func(k string) (string, error) {
		loads++
		return "v-" + k, nil
	}, clk.now)

	for range 3 {
		if v, err := c.Get("a"); v != "v-a" || err != nil {
			t.Fatalf("Get(a) = %q, %v", v, err)
		}
	}
	if loads != 1 {
		t.Errorf("3 Gets within the TTL loaded %d times, want 1", loads)
	}
	clk.t = clk.t.Add(time.Minute)
	c.Get("a")
	if loads != 2 {
		t.Errorf("a Get at exactly the TTL should reload; loads = %d, want 2", loads)
	}
	if s := c.Stats(); s.Hits != 2 || s.Misses != 2 || s.Loads != 2 {
		t.Errorf("Stats = %+v, want 2 hits, 2 misses, 2 loads", s)
	}
}

func TestErrorsAreNotCached(t *testing.T) {
	fail := true
	c := New(time.Minute, func(k int) (int, error) {
		if fail {
			return 0, errors.New("backend down")
		}
		return k * 2, nil
	})
	if _, err := c.Get(21); err == nil {
		t.Fatal("want the loader's error")
	}
	fail = false
	if v, err := c.Get(21); v != 42 || err != nil {
		t.Errorf("Get after the backend recovered = %d, %v; want 42, nil", v, err)
	}
}
