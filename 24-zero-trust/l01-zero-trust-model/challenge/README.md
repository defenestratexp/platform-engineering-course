# l01 challenge: the policy that trusts the office

**Type:** build-to-a-contract. **Time:** 30-45 minutes. **Needs:** Python 3.11+ (nothing
else: no cluster, no network).

## The ticket

> **SEC-2207** · Priority: high
>
> The VPN is being retired. Every internal app now sits behind a proxy (the PEP) that asks
> the policy decision point, `pdp.py`, about every request. The policy it decides with,
> `work/policy.toml`, was translated from the old firewall and VPN rules. The red team's
> report, in one line: "anyone who can get a 10.x address can do anything, and finance's
> payroll access works from any machine, at any time, forever." Rewrite the policy to the
> access contract below.

## Setup

```bash
./setup.sh        # copies starter/policy.toml to work/policy.toml
python3 pdp.py --policy work/policy.toml examples/remote-wiki.json
head -45 pdp.py                               # the request format and every rule key
```

`pdp.py` is the engine: read its docstring for the rule keys it understands and how it
combines rules (deny overrides allow; default deny). You change only `work/policy.toml`.

## The access contract

| Resource | Action | Who (group) | Conditions |
|---|---|---|---|
| `wiki` | `read` | `employees` | MFA, signed in within 12 hours; any device |
| `wiki` | `read` | `contractors` | MFA, signed in within 12 hours, managed device |
| `wiki` | `write` | `employees` | MFA, signed in within 12 hours, managed device |
| `payroll` | `read` | `finance` | MFA, signed in within 60 minutes, managed device, OS patches at most 30 days old, disk encrypted |
| `payroll` | `write` | `payroll-admins` | as payroll read, but signed in within 15 minutes |
| `deploy` | `run` | `sre` | MFA, signed in within 60 minutes, managed device, OS patches at most 14 days old |

And:

- Anyone in the group `suspended` is denied everything, whatever other groups they're in.
- Everything not in the table is denied: other resources, other actions (`deploy`
  `delete`, for instance), people with none of the groups named.
- **Where a request comes from never changes the answer.** The same request from the
  office, from home or from a café gets the same decision.

"Within N minutes" means `auth_age_min` is at most N; "at most N days old" means
`patch_age_days` is at most N.

## Done when

`./verify.sh` prints PASS. It sends every combination of eight users, fifteen
authentication and device states, seven resource/action pairs and three networks through
the PDP with your policy (2,520 requests) and compares each decision with the contract.

## Rules

- No AI assistance. The lesson, `pdp.py`'s docstring and NIST SP 800-207 section 2 are
  your references.
- Don't edit `pdp.py`, `verify.sh` or `examples/`.
- In `MY-NOTES.md`, map each rule you removed or changed to the tenet it broke.

## Clean up

Nothing runs in the background. `rm -rf work` resets the challenge.
