# l04 notes

## Getting in without a shell
The command I used to join the ledger's namespaces, and what `ps` showed:

The first `Permission denied` I hit, why the kernel refused, and what I changed (on which container):

## The four findings
| Finding | Where I found it (path or command) | Value |
|---|---|---|
| deleted journal | | |
| configured cache | | |
| cache's real port | | |
| extra capability | | |

How I decoded CapEff (show the bit arithmetic):

Why memory, not disk, was creeping up:

## Why /ready failed
The mismatch, and how I fixed it without rebuilding the image:

## The hardened launch
Each flag I added, what it stops, and what broke before I got it right:

| Flag | Protects against | Broke anything? |
|---|---|---|

Why the Docker socket mount was the worst item on the review:

## What I'd still want for production
<!-- a custom seccomp profile? user namespaces? a fix for the journal? an image that runs non-root by default? -->

## What verify.sh caught that I missed
