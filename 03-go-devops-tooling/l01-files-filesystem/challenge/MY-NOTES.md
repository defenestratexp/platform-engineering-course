# l01 notes

## Walking
How I walk the tree, and what my code does with a symlink to a directory and a symlink to a file:

Which call gives me size and modification time, and why it's not `os.Stat`:

What I did with an unreadable directory, and how that becomes exit code 1:

## Policies
How I ordered the size-policy deletions, and how I broke ties:

## State file
The exact steps of my atomic write, and what each one protects against:

How I could tell from outside that the file was replaced and not rewritten in place:

## Testing
What I tested with t.TempDir, and what I could have tested with fstest.MapFS instead:

## What verify.sh caught that I missed

## What I'd check first next time
