# l24 notes

Started:            Finished:

## The store
How Append enforces the expected version, what makes a multi-event append atomic, and how
GlobalSeq stays gap-free for a concurrent reader:

## The aggregate
Where state changes (and where it must not). The load / decide / append loop in my own
words, and what happens on a conflict:

## Idempotent commands
How an operation ID makes a retried command safe, and why two concurrent copies can't both
take effect:

## Upcasting
Each upcaster, the value that breaks a truncating conversion, and what I'd do for a v3:

## The projection
My checkpoint, the duplicate / next / gap rule, and why a single global position loses
events when partitions are consumed concurrently:

## Replay
Why the rebuilt model equals the incremental one, and what would break that (clocks, calls,
map order):

## The saga
The order of calls on each failure path, why compensations get their own context, and why a
compensated saga ID must not run again:

## What production would add
(persisted saga state, snapshots, side-by-side rebuilds, semantic locks, ...)

## One bug my tests found, one only verify.sh found

## What I'd say about this in an interview
