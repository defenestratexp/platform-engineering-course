# l13 notes

## From `any` to a settable field
The checks I do on dst, in order, and the panic each one prevents:

## time.Duration
What its Kind is, why that matters, and how I tell it apart from int64:

## Tags
Get vs Lookup on a StructTag, and where the difference mattered (hint: defaults):

## Errors
How I collect every problem, and how I make sure no value leaks into a message:

## Why not unsafe or cgo here
In two sentences, for a teammate who wants to "just use cgo" for a faster parser:

## What verify.sh caught that I missed

## What I'd check first next time
