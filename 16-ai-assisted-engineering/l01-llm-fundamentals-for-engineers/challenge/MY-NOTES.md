# l01 notes

## Tokens, cost and latency (from the tutorial's Try it)
The same 1,000-word incident summary: my estimate of its tokens, and what changes the
estimate (code, log lines, non-English text):

Why a long conversation costs more than its length suggests:

## Which failures I retry, and which I don't
For each row of the attempt table, why it is (or isn't) worth sending again:

Why truncation and refusals are not retried:

## Waiting
My backoff formula, where the jitter comes from, and how Retry-After changes it:

Why the client refuses to wait out a Retry-After longer than MaxRetryAfter:

## Two deadlines
How I tell my attempt timeout from the caller's deadline, and why it matters:

## Streams
What the parser does with a comment line, a multi-line event, and a stream that ends
early:

Why a stream that has started is never retried:

## Structured output
Why "the model was told to return JSON" is not a guarantee, and where my validator is
stricter than the model needs to be:

What my repair message says, and why it names paths:

## One bug my tests found, one only verify.sh found

## What I'd check first next time
