// Command collector is a demo of the package working together: a supervised ward polls a
// fake metrics endpoint that has three replicas, through a two-tier rate limiter, and
// hedges every request. Every few polls the ward hangs on purpose, so the supervisor has
// something to heal.
//
//	go run ./cmd/collector -duration 5s -hang-every 8
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"math/rand/v2"
	"os"
	"os/signal"
	"time"

	"example.com/collector"
)

// fetch pretends to be one replica of a metrics endpoint: usually fast, sometimes very
// slow (the tail latency hedging is for), occasionally failing.
func fetch(ctx context.Context, replica int) (string, error) {
	d := time.Duration(5+rand.IntN(20)) * time.Millisecond
	if rand.IntN(10) == 0 {
		d = 800 * time.Millisecond
	}
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-t.C:
	case <-ctx.Done():
		return "", context.Cause(ctx)
	}
	if rand.IntN(20) == 0 {
		return "", errors.New("503 Service Unavailable")
	}
	return fmt.Sprintf("cpu=%d%%", rand.IntN(100)), nil
}

// waitPulsing waits for the limiter but keeps pulsing while it waits: waiting for a rate
// limit is idle, not hung. It relies on a cancelled Wait taking nothing.
func waitPulsing(ctx context.Context, lim *collector.Limiter, pulse func(), every time.Duration) error {
	for {
		wctx, cancel := context.WithTimeout(ctx, every)
		err := lim.Wait(wctx)
		cancel()
		if err == nil {
			return nil
		}
		if ctx.Err() != nil {
			return context.Cause(ctx)
		}
		pulse()
	}
}

func main() {
	duration := flag.Duration("duration", 5*time.Second, "how long to run")
	hangEvery := flag.Int("hang-every", 8, "hang on purpose after this many polls (0: never)")
	flag.Parse()

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	ctx, cancel := context.WithTimeout(ctx, *duration)
	defer cancel()

	lim := collector.NewLimiter(
		collector.Tier{Limit: 5, Per: time.Second},
		collector.Tier{Limit: 40, Per: time.Minute},
	)
	start := time.Now()
	ward := func(ctx context.Context, pulse func()) error {
		for polls := 1; ; polls++ {
			if err := waitPulsing(ctx, lim, pulse, 100*time.Millisecond); err != nil {
				return err
			}
			v, replica, err := collector.Hedge(ctx, 3, 50*time.Millisecond, fetch)
			switch {
			case ctx.Err() != nil:
				return context.Cause(ctx)
			case err != nil:
				fmt.Printf("%6.2fs  poll %d failed: %v\n", time.Since(start).Seconds(), polls, err)
			default:
				fmt.Printf("%6.2fs  poll %d: %s (replica %d)\n", time.Since(start).Seconds(), polls, v, replica)
			}
			pulse()
			if *hangEvery > 0 && polls%*hangEvery == 0 {
				fmt.Printf("%6.2fs  ward: hanging on purpose\n", time.Since(start).Seconds())
				<-ctx.Done()
				return context.Cause(ctx)
			}
		}
	}
	err := collector.Supervise(ctx, collector.Policy{
		Timeout:     500 * time.Millisecond,
		MaxRestarts: 10,
		OnRestart: func(n int, reason error) {
			fmt.Printf("%6.2fs  supervisor: restart %d: %v\n", time.Since(start).Seconds(), n, reason)
		},
	}, ward)
	fmt.Println("collector stopped:", err)
	if err != nil && !errors.Is(err, context.DeadlineExceeded) && !errors.Is(err, context.Canceled) {
		os.Exit(1)
	}
}
