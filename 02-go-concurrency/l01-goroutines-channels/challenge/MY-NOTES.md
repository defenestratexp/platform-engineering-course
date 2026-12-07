# l01 notes

## The hang
How I reproduced it (input size, workers), what the goroutine dump showed (who was blocked
on what), and why small files didn't hang:

The fix, and why a bigger buffer would not have been one:

## The crash
Which goroutines could close the channel, why it only happened sometimes, and the fix:

## Late logs
What `time.After` inside the loop actually measured, and how I made the deadline start at a
batch's first entry:

## Shipping after a failure
How the other workers learn about the first error, and how many extra sink calls can still
happen (and why):

## The leak
Which goroutine stayed parked after a sink failure or an early stop, on which line, and the
fix:

## Happens-before
Name one place in my fixed code where a channel operation makes a write in one goroutine
visible to another:

## Edge cases verify.sh found that I missed

## What I'd check first next time
