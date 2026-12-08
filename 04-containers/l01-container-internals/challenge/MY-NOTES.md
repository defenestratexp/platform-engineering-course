# l01 notes

## The runtime chain on this host
PID 1 of the gateway, its parent, and its parent's parent (host PIDs and names):

## Gateway: why the stop took ten seconds
Which process got SIGTERM, what its SigCgt said, and how I decoded it:

What I changed, and which process is PID 1 now:

## Batch: how I proved it was memory
Exit code, OOMKilled, the limit, and where I looked once the container had exited:

What `memory.events` would have shown while it ran:

## Spooler: where the zombies come from
Who starts render-job.sh, who its parent is after the shell exits, and why nobody waits for it:

Why `docker top` didn't show them and what did:

What I changed. Would it also work in a Kubernetes pod, and why:

## Exit codes I saw today and what each meant

## What verify.sh caught that I missed
