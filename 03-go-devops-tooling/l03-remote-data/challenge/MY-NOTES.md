# l03 notes

## Retries
Which outcomes I retry and which I don't, and why a 404 is different from a 503:

How I wait between attempts, and what happens to that wait when the run is cancelled:

How many requests my own httptest "503, 503, 200" test saw:

## Timeouts
What bounds one attempt, and what (if anything) bounds the whole run:

## Pagination
How I pass the token back, and what a token containing `&` or `+` would do if I built the URL by hand:

How I detect a looping API:

## Writing and reporting
Why the file is written only after every page succeeded:

How my Idempotency-Key stays the same across retries but differs between runs:

## What verify.sh caught that I missed

## What I'd check first next time
