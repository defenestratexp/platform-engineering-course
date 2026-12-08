# l20 notes

Started:            Finished:

## Status codes
For each of 400, 409, 412, 413, 415, 422, 428: one request that gets it from my server,
and what the client should do next:

## Problem details
Where my problem responses are built, and how middleware errors (413, 429) get the same shape:

## ETags
What my ETag is made of, why it's strong, and where the If-Match compare and the write
happen together:

The order my PUT checks things in (404, 428, 412, body), and why that order:

## Idempotency keys
What I store per key, when I store it, and how two concurrent requests with one key are
kept from both creating:

## Pagination
What's inside my cursor, why it survives inserts and deletes, and how I know there's no
next page:

## Rate limiting
Algorithm, key, and how I compute Retry-After. What changes with 10 replicas:

## Spec review
Anything in openapi.yaml I'd push back on, and why:

## One bug my tests found, one only verify.sh found

## What I'd say about this in an interview
