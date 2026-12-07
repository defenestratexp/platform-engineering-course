// Package sweep holds the helpers behind a nightly maintenance job: counting log lines,
// timing steps, applying a sequence of reversible steps, and retry backoff.
package sweep

import (
	"bufio"
	"fmt"
	"os"
	"time"
)

// CountLines returns the total number of lines in all the files in paths (a final line
// without a trailing newline still counts). It opens the files one at a time and closes
// each one before opening the next, so it works for any number of files, however low the
// process's open-file limit. If any file can't be opened or read, it returns 0 and an error
// that names that file.
func CountLines(paths []string) (int, error) {
	total := 0
	for _, p := range paths {
		f, err := os.Open(p)
		if err != nil {
			return 0, fmt.Errorf("count lines: %w", err)
		}
		defer f.Close()
		sc := bufio.NewScanner(f)
		for sc.Scan() {
			total++
		}
		if err := sc.Err(); err != nil {
			return 0, fmt.Errorf("count lines in %s: %w", p, err)
		}
	}
	return total, nil
}

// LogFunc is a printf-style logger, such as log.Printf.
type LogFunc func(format string, args ...any)

// Prefixed returns a LogFunc that calls logf with prefix put in front of the formatted
// message: Prefixed("web: ", logf)("%d up", 3) logs "web: 3 up".
func Prefixed(prefix string, logf LogFunc) LogFunc {
	return func(format string, args ...any) {
		logf(prefix+format, args)
	}
}

// Timed runs fn and returns its error. After fn returns, it calls logf exactly once, with a
// message that formats as "<name> took <duration>", where duration is a time.Duration (its
// String form) covering the whole of fn's run.
func Timed(name string, logf LogFunc, fn func() error) error {
	start := time.Now()
	defer logf("%s took %v", name, time.Since(start))
	return fn()
}

// Step is one reversible change. Undo may be nil, meaning there is nothing to undo.
type Step struct {
	Name string
	Do   func() error
	Undo func()
}

// Apply runs the steps' Do functions in order. If one fails, Apply stops, calls Undo for
// every step that had already succeeded, in reverse order (the failed step is not undone),
// and returns an error that names the failed step and wraps its error. If every step
// succeeds, no Undo is called and Apply returns nil.
func Apply(steps []Step) error {
	var err error
	done := 0
	defer func() {
		if err != nil {
			for i := done - 1; i >= 0; i-- {
				steps[i].Undo()
			}
		}
	}()
	for _, s := range steps {
		if e := s.Do(); e != nil {
			return fmt.Errorf("step %q: %w", s.Name, e)
		}
		done++
	}
	return nil
}

var attempt int

// NewBackoff returns a function that yields successive retry delays: base, 2*base,
// 4*base, and so on, doubling each call but never more than max (and never negative, however
// many times it's called). Every function returned by NewBackoff has its own independent
// sequence. base and max are positive and base <= max.
func NewBackoff(base, max time.Duration) func() time.Duration {
	return func() time.Duration {
		d := base << attempt
		attempt++
		if d > max {
			d = max
		}
		return d
	}
}

// Options configure a retry Policy. A zero field means "use the default".
type Options struct {
	Attempts int           // default 3
	Base     time.Duration // default 100ms
	Max      time.Duration // default 5s
}

// Policy is a complete retry policy, with every field set.
type Policy struct {
	Attempts int
	Base     time.Duration
	Max      time.Duration
}

// NewPolicy returns a Policy from opts, with defaults filled in for zero fields.
func NewPolicy(opts Options) Policy {
	fillDefaults(opts)
	return Policy{Attempts: opts.Attempts, Base: opts.Base, Max: opts.Max}
}

func fillDefaults(o Options) {
	if o.Attempts == 0 {
		o.Attempts = 3
	}
	if o.Base == 0 {
		o.Base = 100 * time.Millisecond
	}
	if o.Max == 0 {
		o.Max = 5 * time.Second
	}
}
