# l02 notes

## Decoding the stream
What my decoder loop does with an empty document, a `null` document, and a syntax error:

How I numbered documents, and how I know the numbering matches the contract:

## Walking untyped data
How I reached `spec.template.spec.containers` without panicking on a document that doesn't have it:

## Config
How defaults and "keys left out keep their default" work in my loader:

How I made an unknown key fail, and what the error message looks like:

## Images
My tag-parsing rule, tested against `registry.example.com:5000/api`, `api@sha256:...` and `api`:

## List mode
What type go-yaml gave me for numbers, booleans and nested maps, and whether json.Marshal handled them:

## What verify.sh caught that I missed

## What I'd check first next time
