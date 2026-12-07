# l05 notes

## Reproducing
What cmd/load printed on the starter (responses per route, no-answer count, goroutines before
and after):

## Problem 1: the climbing goroutine count
The evidence (which stack, what count, from which tool), pasted:

What the goroutines were blocked on, why they could never wake up, and the fix:

## Problem 2: the hang
The evidence: the goroutines that were stuck, their states, and the lines they were blocked
on, pasted:

Which locks each stuck goroutine held and which it wanted, and the order each code path
takes them in:

The fix, and the rule I documented next to the locks:

## Problem 3: the counters
The race report (both stacks), pasted:

The fix:

## Tools
Which tool found each problem fastest, and which told me nothing useful (and why):

What I'd want on the production dashboard and in the pod spec so next time the evidence is
there before the restart:

## Edge cases verify.sh found that I missed

## What I'd check first next time
