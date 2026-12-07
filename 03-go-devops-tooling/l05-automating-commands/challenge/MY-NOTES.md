# l05 notes

## No shell
How a host name reaches the command, and what would happen with `sh -c`:

## Output and exit codes
How I captured stdout and stderr separately, and how I told "exited non-zero", "timed
out" and "couldn't start" apart:

## Timeouts
What happened with only `CommandContext` when a host's command left a child running:

What I changed so the run moves on, and so nothing is left running afterwards:

## Concurrency
How I capped it, and how I made sure hosts start in file order:

What is shared between goroutines, and how I kept the race detector quiet:

## Canaries and the budget
How the rollout stops after a failed canary, and after the budget is spent:

The worst-case number of failures with my settings, and why it is more than -max-failures:

## What verify.sh caught that I missed

## What I'd check first next time
