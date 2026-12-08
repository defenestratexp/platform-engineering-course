# l16 notes

Started:            Finished:

## The Dockerfile, line by line
For each instruction: what it does, and why it's in that position:

## Sizes
Single-stage size:          Multi-stage size:          What made the difference:

## Static or not
What `file` or `ldd` said about the binary before and after `CGO_ENABLED=0`:

## Users and permissions
Which UID the container runs as, how the app reads a key that is 0600 on my machine,
and what I would change in Kubernetes (l18) instead of loosening the key:

## What .dockerignore keeps out, and how I checked

## No shell: how would I debug this container if it misbehaved?

## What I'd say about this in an interview
