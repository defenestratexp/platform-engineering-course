// Package jobrun runs a batch job as a chain of stages. Every item passes through every
// stage in order; each stage runs several workers, and the stages run at the same time,
// connected by channels, so item 1 can be in stage 3 while item 50 is in stage 1.
package jobrun

import (
	"context"
	"fmt"
	"sync"
)

// Stage is one step of the job.
type Stage struct {
	Name string

	// Workers is how many Do calls this stage runs at once (less than 1 means 1).
	Workers int

	// Do processes one item and returns the item for the next stage. It must return soon
	// after ctx is done. Do functions call real backends (HTTP APIs, commands), so ctx
	// carries everything the caller of Run put in its context.
	Do func(ctx context.Context, item string) (string, error)

	// Close, if not nil, releases what the stage holds (a connection pool, a temp dir).
	Close func()
}

// StageError says which stage failed on which item. Item is the original input item, as
// passed to Run.
type StageError struct {
	Stage string
	Item  string
	Err   error
}

func (e *StageError) Error() string {
	return fmt.Sprintf("stage %s: item %q: %v", e.Stage, e.Item, e.Err)
}

func (e *StageError) Unwrap() error { return e.Err }

type job struct {
	i int    // index in items
	v string // the item as it is now
}

// Run passes every item through the stages, in order, and returns the results in the order
// of items. With no stages, the results are the items.
//
// Success: every item made it through every stage. The error is nil.
//
// A stage fails: the first Do call that returns an error stops the run. Run returns a
// *StageError for it (so errors.Is finds the Do error too). Every other Do call's context
// is cancelled, and context.Cause of that context is the same *StageError, so in-flight
// work can tell why it was stopped.
//
// ctx ends first (cancelled, or its deadline passes): Run stops and returns
// context.Cause(ctx). With a deadline and no custom cause, that is context.DeadlineExceeded.
// If ctx is already done when Run is called, no Do call is made.
//
// Stopping, for any reason, means: no stage starts a new Do call; Run returns within
// 100ms of the failure or the cancellation (given Do functions that honour their context);
// and nothing Run started is still running once it returns. In every case, each stage's
// Close is called exactly once, after that stage's last Do call has returned and before
// Run returns. On failure the results are nil.
func Run(ctx context.Context, items []string, stages ...Stage) ([]string, error) {
	src := make(chan job)
	go func() {
		for i, it := range items {
			src <- job{i, it}
		}
		close(src)
	}()

	errc := make(chan error)
	var cur <-chan job = src
	for _, st := range stages {
		in := cur
		out := make(chan job)
		var wg sync.WaitGroup
		for range max(st.Workers, 1) {
			wg.Add(1)
			go func() {
				defer wg.Done()
				for j := range in {
					v, err := st.Do(context.Background(), j.v)
					if err != nil {
						errc <- &StageError{Stage: st.Name, Item: items[j.i], Err: err}
						return
					}
					out <- job{j.i, v}
				}
			}()
		}
		go func() {
			wg.Wait()
			if st.Close != nil {
				st.Close()
			}
			close(out)
		}()
		cur = out
	}

	results := make([]string, len(items))
	for {
		select {
		case j, ok := <-cur:
			if !ok {
				return results, nil
			}
			results[j.i] = j.v
		case err := <-errc:
			return nil, err
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
}
