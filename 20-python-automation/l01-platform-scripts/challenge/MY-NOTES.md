# l01 notes

## The empty dump
How I reproduced it, and why orders.dump ended up 0 bytes (which process did it, and when):

## Every bug I found in the starter
| Symptom in the ticket | Cause in the code | Fix |
|---|---|---|

## Timeouts
What happens to the child when `subprocess.run(..., timeout=...)` expires, and when that
isn't enough:

## Atomic writes
How my script makes sure a failed dump never replaces a good one, and leaves no temp file:

## Exit codes and output
What a cron wrapper can rely on from stdout, stderr and the exit code:

## What verify.sh caught that I missed

## What I'd check first next time I review someone's backup script
