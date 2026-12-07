# l10 notes

## What `go version -m` showed
A plain build, then with `-trimpath`, with `-tags debugtools`, and with an uncommitted change:

## Version precedence
Why -ldflags wins over build info, and when build info is all you have:

## The `-X` flag
The exact symbol path, and what happens if you get it wrong (does the build fail?):

## Reproducibility
Everything I had to pin down before two builds matched, and how I found each one:

## The lint target
Why `gofmt -l .` on its own is not a gate, and what I did instead:

## Build tags
How the `debug` command is added only with the tag (which file, which line):

## What I'd check first next time
