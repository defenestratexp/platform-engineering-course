# l07 notes

Started:            Finished:

## My middleware order
Draw it, outermost first, and say which responses each layer sees:

## Why that order
What breaks if the recoverer moves inward? If the header middleware wraps routes instead of
the mux?

## The panic check
The temporary route I used, the curl output (status, Connection header), the log line:

## A panic in a goroutine
What I predicted would happen, and what actually happened if I tried it:

## Each header, in one sentence
What attack or mistake each of the five headers prevents:

## What I had to look up (docs, not answers)

## What I'd say about this in an interview
