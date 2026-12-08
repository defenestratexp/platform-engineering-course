# l05 notes

Started:            Finished:

## Open vs ping
What my app does between start and the first request, and what it does with a bad DSN:

## Pool settings
The values I set, and the arithmetic behind them (replicas x max open vs the server's
max_connections):

## The model's interface
The methods, what each returns, and which error means "not found". Why don't handlers see
sql.ErrNoRows?

## Where "expired" lives
Which query enforces it, and why there rather than in the handler:

## Things that leak
Where in my code a connection could leak if I got it wrong, and what stops it:

## What I'd say about this in an interview
