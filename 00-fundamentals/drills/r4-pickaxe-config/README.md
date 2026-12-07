# Git: who set the gateway timeout to 30 seconds?

**Budget:** ~20m  ·  **Needs:** git, Python 3
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f03](../../f03-git/)  ·  **Index:** [drills](../README.md)

## Symptom

From the incident review, 11:00:

> Checkout requests pile up for 30 seconds when the card gateway is slow, and we run out
> of workers. `config/payments.yaml` says the gateway's `timeout_ms` is 30000. It used to
> be 3 seconds. Who changed it, when, and why? If there was a reason, I want to read it
> before anyone changes it back.

## Setup

```bash
./setup.sh
cd work/checkout-svc
```

## Questions

| Key | Question |
| --- | --- |
| `commit` | The commit that set the **gateway** timeout to its current value. |
| `author` | Who authored that commit? |
| `incident` | The incident ID its message gives as the reason. |
| `previous` | The gateway timeout value just before that commit, in ms. |
| `value-changes` | Over the whole history, how many commits changed the gateway timeout's **value**? |

Answers go in `answers.txt`; the commands behind them in `MY-NOTES.md`.

```bash
./verify.sh
```

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can say why the first tool most people reach for gives
the wrong commit here, and the difference between `-S` and `-G`.

## Cleanup

```bash
./teardown.sh
```
