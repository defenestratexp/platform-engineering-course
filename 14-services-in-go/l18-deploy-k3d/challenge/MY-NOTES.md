# l18 notes

Started:            Finished:

## How the image got to the nodes
The commands, and what happened the first time (pull policy, tags):

## The DSN's path
From the lab database's password to the process's flag: every place the value exists, and
who can read it there:

## The key's path
From work/assets/tls/key.pem to a file the app reads in the pod: owner, mode and group at
each step:

## Security context
Each field I set, what it prevents, and which one broke something first:

## Requests and limits
The numbers I chose and how I chose them (what does the app actually use? `kubectl top pod`
if metrics-server is there):

## The database Service
What setup created in the namespace, and why a Service without a selector:

## What didn't work, and the event or log line that told me why

## What I'd say about this in an interview
