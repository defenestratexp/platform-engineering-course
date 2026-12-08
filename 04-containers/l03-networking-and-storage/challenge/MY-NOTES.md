# l03 notes

## Symptom by symptom
| Symptom | The error, word for word | Cause | My change |
|---|---|---|---|

## Name resolution
Why the web couldn't find `notes-api`, and the two ways I could have fixed it:

What `/etc/resolv.conf` says inside the web container now, and who answers on that address:

## Data
Where the API keeps its data, what I mounted there, and why the ownership came out right:

What an anonymous volume would have done instead:

## Exports
UID in the container vs the owner of work/exports on the host, and how I reconciled them:

Who owns the exported files on the host now:

## Read-only
Every path each container writes to, and what backs it:

## Exposure
What's published on the host, on which address, and why the API isn't:

## What verify.sh caught that I missed
