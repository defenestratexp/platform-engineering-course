# l02 notes

Started:            Finished:

## The template set
Which files I parse for the home page, which names each one defines, and which name I
execute (and why that one):

## The path of a static request
`/static/css/main.css`, step by step: what the mux matches, what StripPrefix leaves, which
file is opened:

## Traversal
What happened when I sent `/static/../go.mod` with `--path-as-is`? Who stopped it?

## Failure modes I tried
Renamed a template, broke a `{{ }}`: what did the client see, what did the log say?

## Stretch: directory listings
The approach I picked and its trade-off:

## What I'd say about this in an interview
