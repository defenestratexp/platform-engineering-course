# l14 notes

Started:            Finished:

## The layers
For each layer (unit, handler, end-to-end, integration): what I tested there and why it
belongs at that layer:

## Making it testable
The interfaces I introduced, where they're declared, and which methods each has:
What changed in `main` and the application struct:

## The end-to-end helper
How my test client keeps cookies, handles redirects and gets the CSRF token:

## Integration tests
How each test gets a clean schema, and how I proved nothing is left behind:
Why the test account has DDL rights and `web` doesn't:

## Numbers
Tests and sub-tests:     Coverage of cmd/web:     Slowest test and why:
The lines `go tool cover -html` showed as untested that I decided not to test, and why:

## Data race vs race condition
One of each, from this app:

## What I had to look up (docs, not answers)

## What I'd say about this in an interview
