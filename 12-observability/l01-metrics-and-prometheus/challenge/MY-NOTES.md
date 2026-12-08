# l01 notes

## The arithmetic
For each rule: the value I predicted from the sample series in tests.yml, and how I got it.

| Record | My prediction | promtool said |
|---|---|---|
| error ratio (web, auth) | | |
| p99 (web) | | |
| slow ratio (web) | | |
| errors in 1h | | |
| CPU utilisation | | |
| load per CPU | | |

## The traps
Why a service with no errors disappeared from my first error-ratio rule, and what I did:

What `histogram_quantile` returned before I aggregated across instances, and why that is
not a p99 of the service:

Why my first load-per-CPU rule returned nothing:

What the counter reset in the hidden data would have done to `delta` instead of `rate`:

## Cardinality
One label I would refuse to add to http_requests_total, and where that data should go instead:

## What verify.sh caught that I missed

## What I'd check first next time
