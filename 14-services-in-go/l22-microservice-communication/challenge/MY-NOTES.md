# l22 notes

Started:            Finished:

## The outbox
My tables in the orders database, what one transaction in PlaceOrder writes, and what
breaks if the event is published straight after the commit instead:

## The relay
When an event leaves the outbox, and why the consumer still sees duplicates. What happens
with two relays running at once:

## The consumer
How each event takes effect at most once (what is checked and written, in which
transaction). How a cancel that overtakes its order is handled. Why a failed commit must
return an error:

## Schema evolution
How I handle schema 1 and 2, and what I'd change in the event format before adding schema 3:

## Retry budget
The token arithmetic in my own words, and the amplification during an outage with and
without it (requests per call):

## The breaker
State variables, what the mutex protects, how half-open counts probes, and why outcomes
are a sliding window rather than totals:

## Things this lab doesn't make me do that production would
(dead-letter handling, voiding an authorization when the order never commits, ...)

## One bug my tests found, one only verify.sh found

## What I'd say about this in an interview
