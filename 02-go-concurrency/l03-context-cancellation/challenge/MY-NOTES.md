# l03 notes

## The starter's goroutines
Each goroutine, what it sends or receives, who closes each channel, and every line that can
block forever once the run stops:

## The context tree
Where my derived context comes from, what cancels it, and how the cause gets set:

## Stopping
How a worker learns the run is stopping, and why it can't start one more Do after that:

How Run knows every goroutine has finished before it returns:

## Close
How I made Close run once, after the stage's last Do, on every path:

## Errors
What Run returns in each case (stage failure, caller cancel, deadline, already cancelled),
and why `context.Cause` and not `ctx.Err()`:

## Timing
How long my Run takes to stop under -race, and what would make it slower:

## Edge cases verify.sh found that I missed

## What I'd check first next time
