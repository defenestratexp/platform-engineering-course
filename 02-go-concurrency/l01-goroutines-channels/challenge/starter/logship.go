// Package logship reads log lines, parses them, groups them into batches and ships the
// batches to a collector. Each step is a stage of a pipeline: goroutines connected by
// channels.
//
//	Lines -> Parse (N goroutines) -> Batch -> Ship (M goroutines) -> sink
//
// Every stage takes a done channel. Closing done tells every stage to stop: each one stops
// sending, closes its output channel and lets its goroutines exit.
package logship

import (
	"bufio"
	"fmt"
	"io"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// Entry is one parsed log line.
type Entry struct {
	Time  string // the timestamp, exactly as written
	Level string // DEBUG, INFO, WARN or ERROR
	Msg   string // the rest of the line, possibly empty
}

// ParseLine parses "TIME LEVEL MESSAGE...", where TIME is an RFC 3339 timestamp and LEVEL
// is DEBUG, INFO, WARN or ERROR. Fields are separated by single spaces; the message keeps
// any spaces it contains. ok is false for any other line.
func ParseLine(line string) (e Entry, ok bool) {
	parts := strings.SplitN(strings.TrimSpace(line), " ", 3)
	if len(parts) < 2 {
		return Entry{}, false
	}
	if _, err := time.Parse(time.RFC3339, parts[0]); err != nil {
		return Entry{}, false
	}
	switch parts[1] {
	case "DEBUG", "INFO", "WARN", "ERROR":
	default:
		return Entry{}, false
	}
	e = Entry{Time: parts[0], Level: parts[1]}
	if len(parts) == 3 {
		e.Msg = parts[2]
	}
	return e, true
}

// Lines sends each line of r, without its line ending, on the returned channel, in order.
// Blank lines are skipped. The channel is closed at the end of the input (a read error also
// ends it). If done is closed first, Lines stops: it closes the channel and its goroutine
// exits, whether or not anyone is still receiving.
func Lines(done <-chan struct{}, r io.Reader) <-chan string {
	out := make(chan string)
	go func() {
		defer close(out)
		sc := bufio.NewScanner(r)
		for sc.Scan() {
			line := sc.Text()
			if strings.TrimSpace(line) == "" {
				continue
			}
			out <- line
		}
	}()
	return out
}

// Parse runs workers goroutines (at least 1) that turn lines from in into entries with
// ParseLine. Lines ParseLine rejects are dropped and, if malformed is not nil, counted in
// it. Entries may come out in any order. The returned channel is closed once in is closed
// and every entry has been sent, or once done is closed.
func Parse(done <-chan struct{}, in <-chan string, workers int, malformed *atomic.Int64) <-chan Entry {
	out := make(chan Entry)
	for range max(workers, 1) {
		go func() {
			defer close(out)
			for line := range in {
				e, ok := ParseLine(line)
				if !ok {
					if malformed != nil {
						malformed.Add(1)
					}
					continue
				}
				select {
				case out <- e:
				case <-done:
					return
				}
			}
		}()
	}
	return out
}

// Batch groups entries from in into batches of at most size entries (size < 1 means 1),
// keeping their order. A batch is sent when it is full, when maxWait has passed since its
// first entry arrived, or when in is closed (the last, partial batch). An empty batch is
// never sent. The returned channel is closed once in is closed and the last batch is sent,
// or once done is closed.
func Batch(done <-chan struct{}, in <-chan Entry, size int, maxWait time.Duration) <-chan []Entry {
	size = max(size, 1)
	out := make(chan []Entry)
	go func() {
		defer close(out)
		var buf []Entry
		flush := func() bool {
			if len(buf) == 0 {
				return true
			}
			select {
			case out <- buf:
				buf = nil
				return true
			case <-done:
				return false
			}
		}
		for {
			select {
			case e, ok := <-in:
				if !ok {
					flush()
					return
				}
				buf = append(buf, e)
				if len(buf) >= size && !flush() {
					return
				}
			case <-time.After(maxWait):
				if !flush() {
					return
				}
			case <-done:
				return
			}
		}
	}()
	return out
}

type result struct {
	n   int
	err error
}

// Ship calls sink once per batch from batches, with at most workers calls (at least 1)
// running at once, and returns the number of entries in batches sink accepted.
//
// It returns when batches is closed and every call has returned. If a sink call fails, Ship
// starts no new calls, waits for the calls already running, and returns the first error.
// It does not drain batches after a failure: the caller closes done to stop the stages
// upstream. Closing done also makes Ship stop starting calls.
func Ship(done <-chan struct{}, batches <-chan []Entry, workers int, sink func([]Entry) error) (int, error) {
	workers = max(workers, 1)
	results := make(chan result, workers)
	var wg sync.WaitGroup
	for range workers {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for b := range batches {
				err := sink(b)
				results <- result{n: len(b), err: err}
				if err != nil {
					return
				}
			}
		}()
	}
	wg.Wait()
	close(results)

	shipped := 0
	var first error
	for r := range results {
		if r.err != nil {
			if first == nil {
				first = r.err
			}
			continue
		}
		shipped += r.n
	}
	return shipped, first
}

// Config tunes Run. Values below 1 mean 1; a MaxWait of zero or less means one second.
type Config struct {
	Parsers   int           // Parse goroutines
	Workers   int           // concurrent sink calls
	BatchSize int           // most entries per batch
	MaxWait   time.Duration // longest a partial batch waits for more entries
}

// Stats says what a Run did.
type Stats struct {
	Shipped   int // entries sink accepted
	Malformed int // lines ParseLine rejected
}

// Run ships every well-formed line of r to sink through the pipeline above. It returns
// when everything has been shipped, or soon after the first sink error, which it returns
// wrapped. Either way, once Run has returned, every goroutine it started exits promptly:
// none is left blocked on a channel.
func Run(r io.Reader, cfg Config, sink func([]Entry) error) (Stats, error) {
	if cfg.MaxWait <= 0 {
		cfg.MaxWait = time.Second
	}
	done := make(chan struct{})
	defer close(done)

	var malformed atomic.Int64
	lines := Lines(done, r)
	entries := Parse(done, lines, cfg.Parsers, &malformed)
	batches := Batch(done, entries, cfg.BatchSize, cfg.MaxWait)
	shipped, err := Ship(done, batches, cfg.Workers, sink)

	st := Stats{Shipped: shipped, Malformed: int(malformed.Load())}
	if err != nil {
		return st, fmt.Errorf("logship: %w", err)
	}
	return st, nil
}
