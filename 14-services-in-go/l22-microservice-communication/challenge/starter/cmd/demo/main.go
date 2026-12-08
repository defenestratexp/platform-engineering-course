// Command demo runs the whole flow once, with as much chaos as you ask for, and checks
// the result the way verify.sh does: every order's stock reserved exactly once, cancelled
// orders released, every payment authorized exactly once. Use it while you build:
//
//	go run ./cmd/demo                       # well-behaved broker, payments and databases
//	go run ./cmd/demo -chaos                # duplicates, reordering, failed and ambiguous publishes and commits
//	go run ./cmd/demo -chaos -seed 7 -orders 500
package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"math/rand/v2"
	"net/http/httptest"
	"os"
	"strconv"
	"time"

	"example.com/orders"
	"example.com/orders/sim/broker"
	"example.com/orders/sim/payments"
	"example.com/orders/sim/store"
)

func main() {
	n := flag.Int("orders", 100, "orders to place")
	chaos := flag.Bool("chaos", false, "turn on every failure mode")
	seed := flag.Uint64("seed", 1, "random seed")
	flag.Parse()

	bo, po := broker.Options{Seed: *seed}, payments.Options{Seed: *seed}
	ordersDB, invDB := store.New(), store.New()
	if *chaos {
		bo = broker.Options{Seed: *seed, PublishFailRate: 0.2, PublishAmbiguousRate: 0.2, DuplicateRate: 0.3, MaxDelay: 20 * time.Millisecond}
		po = payments.Options{Seed: *seed, FailRate: 0.2, AmbiguousRate: 0.1}
		ordersDB.SetCommitFailureRate(0.1, *seed)
		invDB.SetCommitFailureRate(0.2, *seed+1)
	}
	b := broker.New(bo)
	defer b.Close()
	pay := payments.New(po)
	ps := httptest.NewServer(pay)
	defer ps.Close()

	skus := []string{"SKU-A", "SKU-B", "SKU-C"}
	invDB.Update(func(tx *store.Tx) error {
		for _, s := range skus {
			tx.Put(orders.TableStock, s, []byte("100000"))
		}
		return nil
	})

	client, err := orders.NewPaymentsClient(orders.ClientConfig{
		BaseURL: ps.URL, MaxAttempts: 5, BaseDelay: time.Millisecond,
		MaxTokens: 100, TokenRatio: 1, // breaker disabled (Window 0)
	})
	if err != nil {
		log.Fatal(err)
	}
	svc := orders.NewService(ordersDB, client)
	relay := orders.NewRelay(ordersDB, b)
	b.Subscribe(orders.TopicOrders, orders.NewConsumer(invDB).Handle)

	ctx := context.Background()
	rng := rand.New(rand.NewPCG(*seed, 99))
	want := map[string]int{}
	placed := 0
	for i := range *n {
		id := fmt.Sprintf("ord-%04d", i)
		items := []orders.Item{{SKU: skus[rng.IntN(3)], Qty: 1 + rng.IntN(5)}}
		var err error
		for try := 0; try < 20; try++ { // the caller retries with the same OrderID
			if _, err = svc.PlaceOrder(ctx, orders.PlaceOrderRequest{OrderID: id, Items: items, AmountCents: 1999}); err == nil {
				break
			}
		}
		if err != nil {
			log.Printf("%s: not placed after 20 tries: %v", id, err)
			continue
		}
		placed++
		cancel := rng.IntN(4) == 0
		if cancel {
			for try := 0; try < 20; try++ {
				if _, err = svc.CancelOrder(ctx, id); err == nil {
					break
				}
			}
		}
		if !cancel || err != nil {
			want[items[0].SKU] += items[0].Qty
		}
		relay.RunOnce(ctx) // errors are expected with -chaos; the next round retries
	}
	for idle := 0; idle < 3; {
		sent, err := relay.RunOnce(ctx)
		if sent == 0 && err == nil {
			idle++
		}
	}
	dctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	if err := b.Drain(dctx); err != nil {
		log.Fatalf("broker did not drain: %v", err)
	}

	ok := true
	invDB.View(func(tx *store.Tx) error {
		for _, s := range skus {
			v, _ := tx.Get(orders.TableStock, s)
			got, _ := strconv.Atoi(string(v))
			fmt.Printf("%s: reserved %d, want %d\n", s, 100000-got, want[s])
			ok = ok && 100000-got == want[s]
		}
		return nil
	})
	dups := 0
	for _, c := range pay.Authorizations() {
		if c > 1 {
			dups++
		}
	}
	fmt.Printf("orders placed %d, payment requests %d, orders authorized more than once %d\n", placed, pay.Requests(), dups)
	fmt.Printf("broker %+v, dead letters %d\n", b.Stats(), len(b.DeadLetters()))
	if !ok || dups > 0 || len(b.DeadLetters()) > 0 {
		fmt.Println("RESULT: WRONG")
		os.Exit(1)
	}
	fmt.Println("RESULT: consistent")
}
