# l05 notes

## Design
Why each Patch field is a pointer, and what nil, a pointer to zero, and a pointer to a value
each mean:

How Decode rejects unknown fields and trailing data:

How Apply avoids sharing Labels with its input:

Why ApplyAll works on the caller's slice (and the version of it that wouldn't):

Why Scale takes a pointer, and what it does with nil:

## Ptr
Why `&0` doesn't compile but `Ptr(0)` works:

## Escape analysis
What `go build -gcflags=-m ./...` says about Ptr and Apply, and why:

## Tests
Edge cases I wrote before running verify.sh:

Edge cases verify.sh found that I missed:
