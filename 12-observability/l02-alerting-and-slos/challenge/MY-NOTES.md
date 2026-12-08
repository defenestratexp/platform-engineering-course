# l02 notes

## The budget
Error budget for 99.9% over 30 days, in minutes of total outage:

Error ratio for each burn rate in the table (14.4, 6, 3, 1):

## Predictions
At 10% errors from minute 0: when does the 1h window cross 14.4x? When does the alert
fire, given `for`? What promtool showed:

After the errors stop: when does the page resolve, and which window decides that?

At 0.4% errors (burn rate 4): which condition fires first, and after how long?

## Why both windows
What my alert did in the 4-minute-spike scenario with only the short window:

What it did after recovery with only the long window:

## Alertmanager
Why the order of my routes matters (which case broke when I reordered them):

What `equal` does in my inhibit rule, and what happened without it:

What I group by, and what I deliberately leave out:

## What verify.sh caught that I missed

## What I'd check first next time
