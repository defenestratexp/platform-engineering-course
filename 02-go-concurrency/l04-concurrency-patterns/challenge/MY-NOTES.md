# l04 notes

## The limit
How I capped concurrency (pool, semaphore, errgroup), and the peak my own fake server
measured:

Why my version keeps the limit busy instead of working in batches of N:

## Timeouts
Where the per-host context comes from, and how it relates to the overall one:

## Two modes
What changes between CollectAll and FailFast in my code, and why:

How in-flight requests get cancelled after the first failure, and how I stop new ones
starting:

## Order
How results end up one per endpoint and sorted, and why that needs no lock:

## Cleanup
Why every response body must be closed, and what verify.sh would have seen if I didn't:

## Rate limits
If the monitoring API also allowed only 20 requests per second, what would I add, and
where?

## Edge cases verify.sh found that I missed

## What I'd check first next time
