# What the fleet owners say

Collected by the platform team for the November commitment review. All three fleets run
in one region on the same general-purpose machine series today.

## web (team storefront)

The customer-facing web and API tier. It has run on this machine series for two years and
there is no plan to move it: the next replatforming isn't on any roadmap before 2030.
Traffic grows about 5% a year. It must not be interrupted.

The current commitment (see `pricing.json`, `existing_commitment`) covers part of this fleet
and expires at the end of the month. Its replacement is what we're deciding.

## batch (team data)

Nightly and daytime ETL jobs. In about four months the team moves these jobs to a newer
machine series (benchmarks show 30% better price-performance). Fourteen months from now the
whole pipeline is retired when the warehouse moves to a managed service. Until then it
needs steady capacity and can't be interrupted mid-run without losing hours of work.

## ci (team developer-experience)

Build and test runners for the nightly suites, 22:00-06:00 UTC on weekdays. Every job is
retried automatically if its VM disappears, and nobody is paged if a run finishes late. The
team estimates that preemptions would cost about 10% extra run time (`spot_rerun_overhead`).
