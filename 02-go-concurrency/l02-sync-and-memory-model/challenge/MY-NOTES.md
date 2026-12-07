# l02 notes

## The starting point
What `go test -race` said about the starter, and how many loader calls my thundering-herd
test counted before any fix:

## What the lock guards
Each field of my Cache, and what protects it (the mutex, an atomic, nothing because it never
changes after New):

## Deduplication
How a second caller finds out a load is running, what it waits on, and how it gets the
result:

Why the "is one running?" check and the "I'm starting one" record are in one critical
section:

Where the loader is called relative to the lock, and what goes wrong otherwise:

## Errors
How a failed load reaches every waiter, and why it isn't cached:

## Memory model
Name the happens-before edge that makes the loaded value visible to the waiting callers:

## vet
Did copylocks flag anything once I added the mutex? What and why:

## Edge cases verify.sh found that I missed

## What I'd check first next time
