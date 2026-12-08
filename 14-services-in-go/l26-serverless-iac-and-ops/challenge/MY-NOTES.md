# l26 notes

Started:            Finished:

## My review of the draft (before running verify.sh)
Every problem I found, and what it would do in production:

## What verify.sh found that I missed

## Identities
The runtime account, the push account and the Pub/Sub service agent: what each is for and
exactly what each is granted, on what:

## The subscription's settings
Ack deadline, retry policy, dead-letter policy, expiration: the value I chose for each and
why it agrees with the service's settings:

## The dead-letter path
What happens to a poison message, step by step, from first delivery to someone reading it.
What breaks if any one piece is missing:

## Checking a plan offline
Why this plan can be computed without credentials, and what would stop that:

## Running it
What I'd alert on, and my procedure for the first dead letter:

## What I'd say about this in an interview
