# l01 notes

## The plan, step by step, and the constraint behind each choice

| Step / setting | Value | Which fact or rule forced it |
|---|---|---|

## Why legacy-batch had to move before the control plane

## Part B: what broke the drain, in the order I found it

For each: the symptom (drain output, load log), the cause, the change.

## The same upgrade on EKS

- How would the control plane, the managed node groups and a Karpenter NodePool each be upgraded?
- What is the EKS equivalent of a maintenance exclusion, and of blue-green for payments?
