# l07 notes

## Which failures I retry, and which I don't
And why a 404 doesn't count against the breaker:

## Backoff
My formula, where the jitter comes from, and how Retry-After changes it:

## POST
Why a POST without a key is never retried, and what has to be identical on every attempt
of a POST with a key:

## Rate limiting
Where the limiter sits, and why retries go through it too:

## The breaker
My state variables, what the mutex protects, and how I made sure only one trial runs when
half-open:

What happens to a call whose retries are cut off by the breaker opening:

## Context
Each place my code waits, and how each one stops when ctx ends:

## One bug my tests found, one only verify.sh found

## What I'd check first next time
