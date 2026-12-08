# l09 notes

## Baseline
`time ./logagg corpus` for the starter (real / user / sys), and what those three numbers told me:

Top 3 functions in the starter's CPU profile (`top -cum`, then flat), and what they mean:

Top 3 allocation sites (`-sample_index=alloc_objects`):

## Changes, one at a time
For each change: what I changed, why the profile pointed there, and the before/after numbers
(benchstat output or `time`):

1.
2.
3.

## Allocations
allocs/op from my benchmark before and after. Which line allocated per input line, and how I
stopped it:

## Concurrency
How many workers by default and why. How results are combined without a data race, and why
the output can't depend on which worker read which file:

What happens to the other workers when one file fails to open:

What the execution trace showed before and after adding workers:

## Final numbers
Speed ratio and allocs/op that verify.sh reported:

What is still serial, and roughly what share of the run it is:

## What verify.sh caught that I missed

## What I'd check first next time
