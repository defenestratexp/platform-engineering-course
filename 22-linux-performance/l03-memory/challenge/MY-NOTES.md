# l03 notes

## What Kubernetes says
Pod status, container lastState (reason, exit code), events. OOM kill or eviction, and how I know:

## What fills the cgroup
memory.stat (anon, file, shmem, inactive_file) and memory.events, read while it runs:

## Why the heap profiler was right and the pod still died

## My fix, and what it costs
What changes for the job's speed, the node's disk, and its memory:

## If the team insists the scratch data must stay in RAM
What they would have to ask for, and what that means for scheduling and cost:
