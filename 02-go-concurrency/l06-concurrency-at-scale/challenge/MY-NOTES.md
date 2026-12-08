# l06 notes

## The design, before any code
The goroutines Supervise and Hedge run, the channel each one owns (who sends, who closes),
and every line that could block forever:

## Supervise
How a hang is detected, and when the timer starts and restarts:

Why each instance has its own heartbeat channel (what the zombie test would have shown
otherwise):

How a panic becomes an error, and why that recover belongs here and nowhere else:

How Supervise knows every instance has returned before it does:

## Hedge
When the next replica starts (delay, failure), and how I stop starting them after a success:

Cancel, then wait, then return: where that happens in my code:

How the "all failed" error keeps every replica's error:

## Limiter
Sliding window vs fixed window vs token bucket, and the case the starter got wrong:

Why checking and recording all tiers happens under one lock:

Why a Wait that gives up takes nothing in my design:

## The demo
Why `waitPulsing` in cmd/collector exists, and what would happen to a ward waiting on the
per-minute tier without it:

## Edge cases verify.sh found that I missed

## What I'd check first next time
