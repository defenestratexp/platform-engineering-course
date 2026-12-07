# l06 notes

## Paging
How my loops end, and why an empty page doesn't end them:

## Retryable or not
My rule for each cloud, and why retrying AccessDenied or 403 forbidden is wrong:

## Backoff
How I compute each wait, where the jitter comes from, and what stops it early:

## Errors
How a caller can still get at the *AWSError / *GCPError after I wrap it:

## The fakes I wrote
What they simulate, and what they didn't that verify's did:

## The real SDKs
Which SDK feature replaces each piece I hand-wrote here (paging, retries), and what I would
tune instead of re-implementing:

## What verify.sh caught that I missed

## What I'd check first next time
