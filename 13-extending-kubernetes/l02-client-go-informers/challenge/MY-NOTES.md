# l02 notes

## Shape
Draw (in text) the path from "someone scales web" to "inventory updated": which goroutine
runs each step, and where the cache, the queue and the API calls are:

## Events to keys
What my handlers enqueue, and why every event can map to the same key here:

What a controller with many primary objects would enqueue instead:

## Level-triggered
How my sync computes the desired data, and why that handles a Deployment deleted while the
controller was down:

## Quiet
How my sync decides there's nothing to write:

What the counting proxy would have seen if I'd read from the API instead of the lister,
or written on every resync:

## The direct-call experiment (handlers calling sync, no queue)
What happened with ten quick scales in a row:

## Leader election
If this ran as two replicas, what I'd add, which object holds the lease, and what each
replica does when it loses it:

## Edge cases verify.sh found that I missed

## What I'd check first next time
