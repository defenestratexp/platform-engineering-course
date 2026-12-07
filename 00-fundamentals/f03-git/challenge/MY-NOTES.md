# f03 notes

## HUM-41: the regression
Known good and known bad points I started from:

The test I gave `git bisect` (manual answers, or the `git bisect run` script) and why it is a
fair test:

Number of bisect steps, and how that compares to log2(number of commits):

First bad commit, and what in its diff causes the bug:

How I fixed main without rewriting published history, and why not `reset` + force-push:

## HUM-44: the lost branch
How I found the lost commits (commands and what they showed):

How I brought them back (cherry-pick, branch + merge, branch + rebase) and why that way:

The conflicts I hit, what each side wanted, and how I combined them:

## What I'd check first next time
