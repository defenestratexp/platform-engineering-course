# l05 notes

## Before the code
Write the sample spec's task graph as a picture (boxes and arrows). Then schedule it
by hand with 2 workers and no approvals, and write down what you expect the runner to
print. Compare once it runs:

## Validation
For each problem code, one sentence on what goes wrong for an agent (or a reviewer) if
the runner lets it through:

Which algorithm I used for cycles, and why "a cycle exists" isn't enough output:

Why the runner reports only syntax errors when there are any:

## Scheduling
What "bounded parallelism" protects in a real agent pool (tokens, review queue,
merge conflicts?), and what my schedule ignores that a real one couldn't:

What a checkpoint is for, and which task in the sample I'd make a checkpoint that
isn't one:

## Lineage
In the sample, which commit broke AC-2.2, which intent drove it, and why no code review
of that commit would have caught it:

Why a pass in an untraced commit doesn't satisfy a criterion:

Why the log order, not the time field, is the history:

## Where this would fail at work
Three ways a team could make this tool say "valid" about a spec that is still bad:

## One bug my own tests found, one only verify.sh found

## What I'd check first next time
