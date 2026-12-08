# l03 notes

## Where the trace broke
The traceparent I sent, and the trace IDs and parent IDs I found in each service's spans
before changing anything:

Each break I found, in the order I found it, and the evidence that pointed to it:

1.
2.
3.

## The invalid headers
What the W3C spec says a receiver must do with an invalid traceparent, and which cases the
tracer's parser got wrong:

## The logs
Why the logs had no trace IDs, even though every handler had a context with a span in it:

How my handler gets the span, and why every call site had to change too:

The line that wasn't JSON, and where it came from:

## Concurrency
Why passing `context.Background()` into the goroutines broke the trace, and what I would
pass if the work had to outlive the request:

## What verify.sh caught that I missed

## What I'd check first next time
