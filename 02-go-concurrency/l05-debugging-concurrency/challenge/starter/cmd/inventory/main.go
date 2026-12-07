// Command inventory serves the inventory API on -addr.
package main

import (
	"flag"
	"log"
	"net/http"
	"runtime"

	"example.com/inventory"
)

func main() {
	addr := flag.String("addr", "127.0.0.1:8080", "listen address")
	flag.Parse()
	// Record blocking and lock contention so the block and mutex profiles have data.
	runtime.SetBlockProfileRate(1)
	runtime.SetMutexProfileFraction(1)
	log.Printf("inventory listening on http://%s (pprof at /debug/pprof/)", *addr)
	log.Fatal(http.ListenAndServe(*addr, inventory.New().Handler()))
}
