// Command inventory runs the Inventory API on a local port, for trying it with curl.
package main

import (
	"flag"
	"log"
	"net/http"
	"time"

	"example.com/inventory"
)

func main() {
	addr := flag.String("addr", "127.0.0.1:8080", "listen address")
	limit := flag.Int("rate-limit", 0, "requests per client per window (0 = no limit)")
	window := flag.Duration("rate-window", time.Second, "rate-limit window")
	flag.Parse()

	srv := &http.Server{
		Addr:              *addr,
		Handler:           inventory.New(inventory.Config{RateLimit: *limit, RateWindow: *window}),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      10 * time.Second,
		IdleTimeout:       60 * time.Second,
	}
	log.Printf("inventory API on http://%s", *addr)
	log.Fatal(srv.ListenAndServe())
}
