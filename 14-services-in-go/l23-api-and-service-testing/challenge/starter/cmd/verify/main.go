// Command verify checks a running provider against a contract file:
//
//	go run ./cmd/verify -contract contracts/checkout-web--inventory.json -url http://127.0.0.1:8080
//
// The provider is reached through a reverse proxy, so your Verify sees an ordinary
// http.Handler. The provider states this command knows how to set up are below; a real
// provider team keeps theirs next to the provider's own tests.
package main

import (
	"flag"
	"fmt"
	"log"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"strings"

	"example.com/contract"
)

func main() {
	file := flag.String("contract", "contracts/checkout-web--inventory.json", "contract file")
	base := flag.String("url", "http://127.0.0.1:8080", "provider base URL")
	flag.Parse()

	c, err := contract.Load(*file)
	if err != nil {
		log.Fatal(err)
	}
	u, err := url.Parse(*base)
	if err != nil {
		log.Fatal(err)
	}
	states := map[string]contract.StateFunc{
		// creating the item may answer 409 when it already exists; either way it exists
		"an item with SKU CT-BOLT-M6 exists": func() error {
			res, err := http.Post(*base+"/v1/items", "application/json",
				strings.NewReader(`{"sku":"CT-BOLT-M6","name":"M6 bolt","quantity":120}`))
			if err != nil {
				return err
			}
			res.Body.Close()
			if res.StatusCode != 201 && res.StatusCode != 409 {
				return fmt.Errorf("creating the item: %s", res.Status)
			}
			return nil
		},
	}
	ms := contract.Verify(c, httputil.NewSingleHostReverseProxy(u), states)
	for _, m := range ms {
		fmt.Println(m)
	}
	if len(ms) > 0 {
		fmt.Printf("%s -> %s: %d mismatch(es)\n", c.Consumer, c.Provider, len(ms))
		os.Exit(1)
	}
	fmt.Printf("%s -> %s: %d interactions verified\n", c.Consumer, c.Provider, len(c.Interactions))
}
