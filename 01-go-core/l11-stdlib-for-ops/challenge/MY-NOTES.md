# l11 notes

## Timeouts
Which timeout I used, and exactly which phases of a request it covers:

What happened when I pointed a version without a timeout at a hanging endpoint:

## Bodies and connections
What I do with the body, in what order, and why that lets the connection be reused:

How I capped it at 1 MiB:

## Reading targets
How I read lines (and what bufio.Scanner does with a line longer than its buffer):

## Output
How I got exactly these keys from slog, and how I kept `error` out of successful lines:

## Latency
Why `time.Since` is safe here even if the wall clock jumps:

## What verify.sh caught that I missed

## What I'd check first next time
