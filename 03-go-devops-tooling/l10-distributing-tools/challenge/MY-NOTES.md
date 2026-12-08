# l10 notes

## The broken target
Which target failed before I changed anything, the exact error, and why the build
constraint caused it:

The constraint I chose instead, and how I proved each target now compiles exactly one
implementation (`go list -f '{{.GoFiles}}'` with each GOOS):

## Version information
How the version gets into the binary, and how I checked the linker actually set it:

Where `commit` and `modified` come from, and what my tool prints when built outside Git:

## Reproducibility
What made my first two builds differ (if they did), and how I found out:

Why `vcs.modified` was `true` at some point (if it was), and the fix:

## The release script
How the script fails when one target doesn't build, and how I tested that:

What `file` and `go version -m` show for the macOS and Windows binaries:

## If this went to real users
What I'd add next (archives, SBOM, signing, a container image, completion) and in what
order:

## What verify.sh caught that I missed

## What I'd check first next time
