// Command load sends the production request mix to an inventory server for a while and
// reports what happened: requests per status, requests that never got an answer, and the
// server's goroutine count before and after.
package main

import (
	"flag"
	"fmt"
	"io"
	"math/rand/v2"
	"net/http"
	"os"
	"sort"
	"strings"
	"sync"
	"time"
)

var warehouses = []string{"ams", "fra", "iad", "lhr", "nrt", "ord", "sfo", "sin", "syd", "gru"}

func goroutines(base string) string {
	resp, err := http.Get(base + "/debug/goroutines")
	if err != nil {
		return "?"
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return strings.TrimSpace(string(b))
}

func main() {
	base := flag.String("url", "http://127.0.0.1:8080", "server base URL")
	dur := flag.Duration("d", 10*time.Second, "how long to send load")
	workers := flag.Int("c", 16, "concurrent clients")
	flag.Parse()

	before := goroutines(*base)
	client := &http.Client{Timeout: 3 * time.Second}
	var mu sync.Mutex
	counts := map[string]int{}
	var wg sync.WaitGroup
	stop := time.Now().Add(*dur)
	for range *workers {
		wg.Go(func() {
			for time.Now().Before(stop) {
				var resp *http.Response
				var err error
				route := ""
				switch p := rand.IntN(10); {
				case p < 4:
					route = "lookup"
					resp, err = client.Get(fmt.Sprintf("%s/lookup?id=%d", *base, rand.IntN(1000)))
				case p < 7:
					route = "transfer"
					a, b := warehouses[rand.IntN(10)], warehouses[rand.IntN(10)]
					resp, err = client.Post(fmt.Sprintf("%s/transfer?from=%s&to=%s&n=1", *base, a, b), "", nil)
				case p < 9:
					route = "report"
					resp, err = client.Get(*base + "/report")
				default:
					route = "stats"
					resp, err = client.Get(*base + "/stats")
				}
				key := route + " "
				if err != nil {
					key += "NO ANSWER (" + err.Error() + ")"
				} else {
					io.Copy(io.Discard, resp.Body)
					resp.Body.Close()
					key += resp.Status
				}
				mu.Lock()
				counts[key]++
				mu.Unlock()
			}
		})
	}
	wg.Wait()
	var keys []string
	for k := range counts {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	for _, k := range keys {
		fmt.Printf("%7d  %s\n", counts[k], k)
	}
	fmt.Printf("server goroutines: %s before, %s after\n", before, goroutines(*base))
	if len(keys) == 0 {
		os.Exit(1)
	}
}
