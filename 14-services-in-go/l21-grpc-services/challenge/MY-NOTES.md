# l21 notes

Started:            Finished:

## The proto
Why `price` is a message field and not an `int64`; what `reserved 4` protects against; one
change to `Product` that would be safe and one that would break old clients:

## Interceptors
Where auth happens for unary and for streaming calls, how the health service is exempt, and
what my stream wrapper is for:

## Status codes
Each code my server returns and the situation that produces it. Why pricing's NOT_FOUND
isn't passed through as NOT_FOUND:

## Deadlines and cancellation
The context each pricing call gets, its deadline in each of the three cases (caller 300ms,
no caller deadline, caller 10s), and what I saw in cmd/pricing's log with `-slow 3s`:

## Metadata
Incoming vs outgoing metadata, and how the request id gets to pricing and back to the caller:

## Load balancing
Why one client's calls all land on one pod behind a ClusterIP Service, and two fixes:

## One bug my tests found, one only verify.sh found

## What I'd say about this in an interview
