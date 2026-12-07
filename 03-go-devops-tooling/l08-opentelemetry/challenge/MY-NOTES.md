# l08 notes

## Setup
What Setup creates, in what order, and what the returned shutdown does:

What I lost before I flushed on exit:

## Propagation
The traceparent I sent with curl, and where its trace ID and span ID showed up in each
service's spans:

What injects the header on the way out, and what extracts it on the way in:

## My spans
How reserve-stock becomes the parent of the client span (what carries it):

How I set the error status and the out_of_stock event:

## Sampling
Which sampler I used, and what happens to an unsampled request in each service:

Why the counter still counts it:

## Metric attributes
What I would never put on shop.checkout.requests, and why:

## What verify.sh caught that I missed

## What I'd check first next time
