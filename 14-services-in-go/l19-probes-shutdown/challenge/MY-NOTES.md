# l19 notes

Started:            Finished:

## Before: a rollout of the starter
What the curl loop showed while the old pods were replaced:

## Liveness vs readiness
What each endpoint checks, and what would happen in a database outage if I had swapped them:

## Timeouts
The readiness handler's own timeout, the probe's timeoutSeconds, periodSeconds and
failureThreshold, and how they relate:

## Shutdown
What happens, step by step, between SIGTERM and exit. My drain bound vs
terminationGracePeriodSeconds:

## The break-the-database check
How I broke it, and what get pods / endpointslices / describe pod showed (READY, RESTARTS,
events):

## After: a rollout of my version
What the curl loop showed this time:

## What I'd say about this in an interview
