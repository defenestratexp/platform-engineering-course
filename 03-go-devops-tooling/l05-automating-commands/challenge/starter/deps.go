package main

// The challenge ships golang.org/x/sync in vendor/ so it builds offline. This blank import
// keeps it part of the build; delete it once your own code imports errgroup.
import _ "golang.org/x/sync/errgroup"
