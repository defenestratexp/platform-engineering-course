# l06 notes

## Before I looked at the numbers
What result in a tier would make me restrict agents there? What would make me expand?
(Write this first. Changing it after seeing the data is the thing to avoid.)

## The classification rules
For each rule, one way the opposite choice would have biased the result, and in which
direction:
1. Bots excluded:
2. AI-assisted from label, trailer or cost record:
3. Tier by most severe path:
4. Unmerged PRs left out of the metrics:
5. First deploy by time:
6. Failure attribution through `caused_by_pr`:
7. Rework window and reverts:

Which signal of AI assistance I trust most, and why (think about who can forget, fake
or omit each one):

## What the data says
The blended ("all") comparison, and what it would have led the director to do:

The per-tier comparison, and why it tells a different story:

How many PRs each conclusion rests on, and how much one more failure would move it:

Something this data can't tell me (confounders: who picks AI for which tasks?):

## The recommendation
Why each tier got its decision:

What I'd put in front of a person who wants "AI adoption %" on the dashboard:

## Cost and data boundaries
Why abandoned work belongs in cost per accepted change:

Which code in this org I would never send to an external model endpoint, and how that
is enforced rather than remembered:

## One bug my own checks found, one only verify.sh found

## What I'd check first next time
