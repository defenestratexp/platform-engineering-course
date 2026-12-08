# l11 notes

Started:            Finished:

## The users table
The DDL I wrote, and why each column has the type and size it has:

## Password storage
The cost I chose and how long one hash takes on my machine:
What happens with a 100-byte password, and where I catch it:

## Duplicate emails
How the app knows an email is taken, and why not SELECT first:

## Sessions at login and logout
Where I renew the token, in what order relative to storing the user ID and redirecting:
The attack this prevents, in two sentences:

## CSRF
Each layer I kept, what it stops, what it misses:
Where the check sits in the middleware chain, and why it has to be there:

## Protected routes
How a new protected route gets the rule without anyone remembering to add an `if`:

## What I had to look up (docs, not answers)

## What I'd say about this in an interview
