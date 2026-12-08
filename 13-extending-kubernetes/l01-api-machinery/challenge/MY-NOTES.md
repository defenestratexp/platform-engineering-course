# l01 notes

## bump
What the naive version did with five copies at once, and why:

How my version notices another writer, and what it does then:

How many retries, with what backoff, and why that number:

## apply
How a GroupVersionKind from the file becomes a URL in my code:

What the server sent back for a conflict (the exact message), and how I turned it into
exit 3:

Why a field I stop sending disappears, but team-dashboard's keys don't:

What would go wrong if I applied a fully populated `corev1.ConfigMap` struct:

## watch
What my watch does when the channel closes, and which resourceVersion it resumes from:

Where a 410 showed up (from `Watch()`, or as an event?), and how I detected it:

Why a relist on reconnect would have broken the contract:

## Edge cases verify.sh found that I missed

## What I'd check first next time
