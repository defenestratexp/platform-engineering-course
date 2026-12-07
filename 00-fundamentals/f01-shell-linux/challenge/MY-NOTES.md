# f01 notes

## Before I started
What I expected to be hard:

## Design
How the script reads input (one pass? temp file? awk?) and why:

How it validates arguments before printing anything:

## Exit codes
How each exit code is produced, and where a failure could be swallowed (pipes, `local`, subshells):

## Signals
What happens, step by step, when the process group gets SIGTERM while the script is reading a slow stdin:

Why the exit status is 143:

## What verify.sh caught that I missed

## What I'd check first next time
