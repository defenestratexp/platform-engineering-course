// Command fakellm runs the fake model API on a local port, replaying a scenario file,
// so you can try a client by hand with curl or your own program:
//
//	go run ./cmd/fakellm -script scenarios/hello.json
//	curl -s localhost:8099/v1/generate -d '{"model":"fake-1","messages":[{"role":"user","content":"hi"}]}'
//
// A scenario file is a JSON array of steps (see fakellm.Step). Each accepted request
// gets the next step; -loop starts again from the first step when they run out.
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"

	"example.com/fakellm"
)

func main() {
	addr := flag.String("addr", "127.0.0.1:8099", "address to listen on")
	script := flag.String("script", "", "scenario file: a JSON array of steps")
	loop := flag.Bool("loop", false, "repeat the steps forever instead of failing when they run out")
	flag.Parse()
	if *script == "" {
		fmt.Fprintln(os.Stderr, "usage: fakellm -script scenarios/hello.json [-addr 127.0.0.1:8099] [-loop]")
		os.Exit(2)
	}
	b, err := os.ReadFile(*script)
	if err != nil {
		log.Fatal(err)
	}
	var steps []fakellm.Step
	if err := json.Unmarshal(b, &steps); err != nil {
		log.Fatalf("%s: %v", *script, err)
	}
	if len(steps) == 0 {
		log.Fatalf("%s: no steps", *script)
	}
	s := fakellm.Steps(steps...)
	if *loop {
		s = fakellm.Loop(steps...)
	}
	h := fakellm.NewHandler(s)
	logged := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h.ServeHTTP(w, r)
		recs := h.Recorded()
		if len(recs) > 0 {
			last := recs[len(recs)-1]
			if last.Rejected != "" {
				log.Printf("request %d rejected: %s", len(recs), last.Rejected)
			} else {
				log.Printf("request %d -> step %d (%d messages, stream=%v)", len(recs), last.Step, len(last.Request.Messages), last.Request.Stream)
			}
		}
	})
	log.Printf("fake model API on http://%s/v1/generate, %d step(s) from %s", *addr, len(steps), *script)
	log.Fatal(http.ListenAndServe(*addr, logged))
}
