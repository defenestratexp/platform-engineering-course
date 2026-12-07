# l12 notes

## Before the first verify.sh run
The cases I listed from the contract, rule by rule:

## First score
Coverage: ___%   Mutants survived: ___ of ___

## Each survivor
For each: the rule it broke, why my tests missed it, the test I added:

1.

2.

3.

## Boundaries
Which rules had a boundary (>, >=, exactly N), and the values I chose on each side:

## Fakes
How I faked the Source, and how I faked the metrics service (what did httptest give me that
a fake http.Client wouldn't?):

## Coverage vs mutation score
Did 100% coverage mean the mutants died? What does that tell you about coverage?

## What I'd check first next time
