# l02 notes

## The loop
Draw it: build the request, call the model, run the tools, decide. Where each stop
condition lives in my code:

## My tools, read as the model reads them
Paste the description of each tool. For each: what question it answers, when the model
should NOT use it, and what its error messages tell the model to do next:

## Errors
Which failures go back to the model as a result, and which end the run? Why the
difference?

## Concurrency
How I split a reply into stages, what bounds parallelism, and why results still go back
in call order:

## Budget and context
What MaxSteps protects against. What MaxResultBytes protects against. Where the cost of
a run actually goes (per the tutorial), and the next control I'd add:

## The trace
A run of the sample task (data/) through my agent with a fake script: paste the trace
and explain one line you'd alert on in production:

## Evals
Three tasks I'd put in an eval set for this agent, what "pass" means for each, and how
many runs I'd need before believing a change helped:

## One bug my tests found, one only verify.sh found

## What I'd check first next time
