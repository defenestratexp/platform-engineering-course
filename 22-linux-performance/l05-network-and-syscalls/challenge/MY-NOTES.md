# l05 notes

## What quotes is doing while a request is in flight
The strace command I used, and the lines that matter (syscall, args, return, duration):

## Why that call waits
The ss output for the address it waits on, and what each queue column means here:

## The counter that proves it
Before / after one request:

## My fix, and why a shorter timeout would not have been one

## How you'd catch this in monitoring before a user does
