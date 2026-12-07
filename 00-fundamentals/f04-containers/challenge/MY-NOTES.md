# f04 notes

## Base images
Build stage base and why; runtime base and why (size, shell or not, libc, users):

Did I pin them? Tag, digest, and what each protects against:

## Layer order and cache
Which steps rebuild when I change one line of `main.go`? Why?

## The binary
Static or dynamic? How I checked:

## Non-root
Which UID/GID, how it is set, and what would break if the service needed port 80:

## PID 1 and stopping
Which process is PID 1 in my container:

What happens, step by step, from `docker stop` to exit code 0:

What I'd see if I'd used a shell wrapper without `exec`:

## Sizes
Image size, and the size of a single-stage build for comparison:

## What verify.sh caught that I missed
