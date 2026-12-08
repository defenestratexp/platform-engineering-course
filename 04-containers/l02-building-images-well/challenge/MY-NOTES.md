# l02 notes

## Before
Size, user, code-only rebuild time of the starting image, and where the token showed up:

## The secret
Every place the token was visible before (history, layers, config), and how I proved each:

How the token reaches the download step now, and why that isn't recorded anywhere:

## The .env
How it got in, and the two things that now keep it out:

## Base image
What I chose for each stage, what I considered and rejected, and why (size, libc, CVEs, debuggability):

## Cache
The order of my final stage, and which steps re-run after a code change, a requirements change and a token rotation:

Code-only rebuild time after:

## Non-root and health
Which UID, what it can write to, and the health check command (and why not curl):

## Labels
How VERSION and VCS_REF become labels, and where I declared the ARGs (and why there):

## If this ran on arm64 nodes too
What I'd change to build both platforms, and which stage would run under emulation:

## What verify.sh caught that I missed
