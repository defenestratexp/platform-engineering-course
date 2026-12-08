# l04 notes

## Threat model (write this before the code)
Where untrusted text enters the agent (who could have written it?):

Where data leaves the agent (who could read it?):

Which tools change things, and the worst each could do:

## The three experiments
For each one, which control stops it, and which control would stop it if that one failed:
1. Injection in a log line:
2. Secret exfiltration:
3. Restart without approval:

## Redaction
Patterns I chose and one string each would wrongly redact if I loosened it:

What redaction can't catch (and what would have to catch it instead):

## Approvals
Why the person is asked last, after every automatic check:

What the approver sees, and what would make them rubber-stamp it:

## Audit
A question an incident reviewer would ask that my audit log answers, and one it can't:

## Measuring this in a team
How I would tell whether the agent is helping the pilot team, without counting
"suggestions accepted" or "lines generated":

## One bug my own testing found, one only verify.sh found

## What I'd check first next time
