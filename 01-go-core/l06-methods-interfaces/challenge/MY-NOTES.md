# l06 notes

## `alert rejected: <nil>`
What the returned interface value held (type and value), why `err != nil` was true, and the fix:

## Counters always 0
Which receiver kind the methods had, what got copied, what vet said, and the fix:

## Method sets
Why `SenderFunc(f)` didn't satisfy `Sender`, and which types (T or *T) have which methods:

## Testability
What NewDispatcher's parameter type was, what it is now, and why "accept interfaces, return
structs" applies:

## The nil *Counter
How a method can be called on a nil pointer without panicking:

## Edge cases verify.sh found that I missed
