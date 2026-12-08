# l25 notes

Started:            Finished:

## What was wrong with the first version
Each symptom in the ticket, the line of code behind it, and how I proved it before fixing:

## Start-up
What runs before the server listens, what I moved to first use, and how a failed load is
retried:

## The envelope
How I tell the three request forms apart, and what makes a request poison:

## Acknowledging
When I answer 2xx, 4xx and 5xx, and what Pub/Sub does with each. What actually stops a
poison message being retried forever:

## Duplicates
My dedup (what is remembered, for how long, how much), what happens to a duplicate that
arrives while the original is in flight, and why in-memory dedup isn't enough on Cloud Run:

## Shutdown
The sequence from SIGTERM to exit, and why my timeout is what it is:

## Cost model
My arithmetic for each field, and one sentence on what would change the answer:

## One bug my tests found, one only verify.sh found

## What I'd say about this in an interview
