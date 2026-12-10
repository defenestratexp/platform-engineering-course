# l04 notes

## Kubernetes
How I list (and page) Deployments, and what the label selector does on the server:

How I add one label without touching the others (which patch type, and why not a
read-modify-replace):

How the watch starts where the list left off, and what a 410 Gone would mean:

## Cloud Storage
How the client finds credentials (ADC) in real life, and why it didn't need any here:

Why the PATCH precondition makes the client library retry a 503, and what happens to a
concurrent label change with and without it:

## Idempotency
How I proved a second `--apply` writes nothing:

## AWS
What the same tool would look like with boto3 (paginator, tagging call, retries):

## What verify.sh caught that I missed
