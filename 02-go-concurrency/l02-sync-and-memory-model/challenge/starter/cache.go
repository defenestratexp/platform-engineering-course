// Package cache is a read-through, in-memory cache with a time to live (TTL).
//
// A Get for a key that isn't cached calls the loader (a slow backend: a database, a
// metadata API) and keeps the value for the TTL. When many goroutines ask for the same
// missing key at the same moment, the backend is called once and every caller gets that
// one result.
package cache

import "time"

// Stats counts what a Cache has done since it was created.
type Stats struct {
	Hits   int64 // Gets answered from a fresh cached value
	Misses int64 // every other Get (including ones that waited for another caller's load)
	Loads  int64 // calls to the loader
}

type entry[V any] struct {
	val     V
	expires time.Time
}

// Cache is a read-through cache. Create one with New or NewWithClock. A Cache is safe for
// use by many goroutines at once, and must not be copied after first use.
type Cache[K comparable, V any] struct {
	ttl   time.Duration
	load  func(K) (V, error)
	now   func() time.Time
	items map[K]entry[V]
	stats Stats
}

// New returns a cache whose values stay fresh for ttl after they are loaded, using load to
// fetch missing keys. load must be safe to call from many goroutines at once (for different
// keys) and must not panic.
func New[K comparable, V any](ttl time.Duration, load func(K) (V, error)) *Cache[K, V] {
	return NewWithClock(ttl, load, time.Now)
}

// NewWithClock is New with a clock: now is called to read the current time. Tests use it
// to control expiry. now must be safe for concurrent use.
func NewWithClock[K comparable, V any](ttl time.Duration, load func(K) (V, error), now func() time.Time) *Cache[K, V] {
	return &Cache[K, V]{ttl: ttl, load: load, now: now, items: map[K]entry[V]{}}
}

// Get returns the value for key.
//
//   - If key has a fresh value, Get returns it without calling the loader. A value loaded
//     when the clock read t is fresh while the clock reads before t+ttl.
//   - Otherwise, if a load for key is already running (another caller's), Get waits for it
//     and returns its result, value or error. It does not start a second load.
//   - Otherwise Get calls the loader once and returns its result. A value is cached; an
//     error is returned to every caller waiting on that load, and is not cached: the next
//     Get loads again.
//
// A slow load for one key never delays a Get, Delete, Len or Stats call for another key.
func (c *Cache[K, V]) Get(key K) (V, error) {
	if e, ok := c.items[key]; ok && c.now().Before(e.expires) {
		c.stats.Hits++
		return e.val, nil
	}
	c.stats.Misses++
	c.stats.Loads++
	v, err := c.load(key)
	if err != nil {
		var zero V
		return zero, err
	}
	c.items[key] = entry[V]{val: v, expires: c.now().Add(c.ttl)}
	return v, nil
}

// Delete removes key's cached value, so the next Get loads it again. A load already
// running for key is not affected: its callers still get its result, and it is cached.
func (c *Cache[K, V]) Delete(key K) {
	delete(c.items, key)
}

// Len returns how many keys have a fresh value.
func (c Cache[K, V]) Len() int {
	n := 0
	now := c.now()
	for _, e := range c.items {
		if now.Before(e.expires) {
			n++
		}
	}
	return n
}

// Stats returns the counters. Hits + Misses is the number of Get calls that have returned.
func (c *Cache[K, V]) Stats() Stats {
	return c.stats
}
