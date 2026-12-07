# l04 notes

## Parsing
How I got flags to work after positionals, and what `--dry-run false` does in my tool:

How I tell "the user passed -o table" from "-o is at its default":

## Precedence
The function that resolves file and output, and the test that proves each layer:

## Output
What goes to stdout and what to stderr, and how I make sure stdout is empty on an error:

## Signals
How long `drain --interval 5s` took to exit after Ctrl-C, before and after I fixed it:

How I tell SIGINT from SIGTERM for the exit code:

What state the fleet file is in if the signal arrives mid-step, and why:

## Testing
What my run() signature looks like and what my tests cover:

## What verify.sh caught that I missed

## What I'd check first next time
