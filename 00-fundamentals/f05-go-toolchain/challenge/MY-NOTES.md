# f05 notes

## Reading the starter
What `go doc -all .` showed, and what is exported vs unexported:

How `cmd/spanconv` imports the package (module path + directory):

## Design
How Parse walks the string (byte by byte? regexp? strings functions?) and why:

How it enforces unit order and "each at most once":

How it detects overflow, and where overflow can happen (a single number, a multiplication, the sum):

How Format handles negatives, including the most negative Duration:

## Tests
Edge cases I wrote myself before running verify.sh:

Edge cases verify.sh found that I missed:

## Compiler and vet errors I hit
Exact message, what it meant, fix:

## What I'd check first next time
