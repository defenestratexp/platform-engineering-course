// Must NOT build: v2 removed WithMaxRetries.
package main

import shipit "go.example.com/shipit/v2"

func main() { _ = shipit.WithMaxRetries }
