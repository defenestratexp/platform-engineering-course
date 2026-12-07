# l02 notes

## Working, per scenario

For each: the principal the pod actually ends up as, the first broken link, and the file and
field that prove it.

| ID | Principal the pod gets | First broken link (file: field) | Code |
|---|---|---|---|

## The scenario that took longest, and what I'd check first next time

## G09: how long would I wait, and what would I do if it still failed after that?

## In my own words

- Why does a pod on a `GCE_METADATA` node pool ignore its KSA annotation?
- What does each half of the GSA link (annotation, `workloadIdentityUser`) prove, and who owns each?
- Why does an IRSA pod need restarting after its service account is annotated, and why doesn't the trust policy care about the pod at all?
- What does Pod Identity remove compared with IRSA, and what does it add (the agent)?
