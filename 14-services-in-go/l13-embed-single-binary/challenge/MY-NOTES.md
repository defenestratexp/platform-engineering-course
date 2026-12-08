# l13 notes

Started:            Finished:

## Where the directive lives
The file I put `//go:embed` in, and why it couldn't go in `cmd/web`:

## Paths
The URL path of the stylesheet, the path inside the embedded FS, and every step between:
Did I need `StripPrefix` or `fs.Sub`? Why?

## What got embedded
How I checked which files are in the binary (and whether anything was silently skipped):
Binary size before and after:

## What stays out
Why the TLS key is still on disk, and how I proved it isn't in the binary:

## What I had to look up (docs, not answers)

## What I'd say about this in an interview
