# l02 notes

## Parsing
How I made `--file` and `-o` work after the subcommand, and how I tell "given on the
command line" from "default":

## Idempotency
How `set` decides there's nothing to do, and how I proved the file wasn't touched:

## Signals
Starter: what Ctrl-C during `ramp --interval 5` left in the file, and the exit code:

Mine: the same, and how I handle SIGTERM (which Python doesn't handle by default):

## Streams and exit codes
How I make sure stdout is empty on an error, and what happens with `| head -n 1`:

## What verify.sh caught that I missed

## argparse vs click/Typer for this tool, and why
