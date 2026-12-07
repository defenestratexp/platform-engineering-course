package resilient

// The challenge ships golang.org/x/time in vendor/ so it builds offline. This blank import
// keeps it part of the build; delete it once your own code imports rate.
import _ "golang.org/x/time/rate"
