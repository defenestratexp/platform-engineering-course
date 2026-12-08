# l03 notes

## One question, message by message
A developer asks their coding agent "how much error budget does checkout have left?".
Host, client, server, model: who sends what to whom, in order, until the answer appears:

## Stateless
What a server on revision 2026-07-28 may not remember between requests, and what that
buys an operator running it behind a load balancer:

How a legacy client (initialize handshake) and this server find out they can't talk:

## Two kinds of error
Which failures I return as JSON-RPC errors and which as isError results, and why a model
benefits from the difference:

## Read-only by construction
Three reasons an agent connected to this server cannot change the catalog. Which of them
would survive a prompt injection, and which are only hints?

What I would need to add (and review) before offering a write tool such as
update_slo_objective:

## The transport
Why nothing but MCP messages may go to stdout, and what my server does with a line it
can't parse:

What changes if this server moves to streamable HTTP for 400 teams (auth, scoping,
rate limits):

## One bug my own testing found, one only verify.sh found

## What I'd check first next time
