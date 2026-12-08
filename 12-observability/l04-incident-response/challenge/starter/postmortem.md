# Postmortem: <fill in: a short, blameless title>

**Status:** draft  ·  **Incident date:** <fill in>  ·  **Authors:** <fill in>  ·  **Severity:** <fill in>

Blameless: describe what the system and the process allowed, not who slipped. Replace
every `<fill in ...>` placeholder. verify.sh checks the sections marked (required).

## Summary (required)

<fill in: two or three sentences. What broke, for whom, for how long, and how it was fixed.>

## Impact (required)

<fill in: quantify it. Which users or requests, what fraction failed, for how many minutes,
how much of the 30-day error budget it used.>

## Detection

<fill in: how we found out (which alert, when), and how long after the start that was.>

## Timeline (required)

All times UTC. One entry per line, starting with the time, e.g. `- 14:02 alert fired`.
Include at least: the trigger, detection, each mitigation step, recovery, and the fix.

- <fill in>

## Contributing factors (required)

What made this possible, and what made it worse or longer. At least two, as list items.
A trigger is not the whole story: ask why the trigger was able to do harm.

- <fill in>

## Mitigation and resolution

<fill in: what stopped the bleeding, and what fixed it for good. Why in that order.>

## What went well

- <fill in>

## What went wrong

- <fill in>

## Where we got lucky

- <fill in>

## Action items (required)

Each item has an owner (a team or a role is fine) and a type: prevent, detect, or mitigate.

| Action | Type | Owner | Due |
|---|---|---|---|
| <fill in> | <fill in> | <fill in> | <fill in> |
