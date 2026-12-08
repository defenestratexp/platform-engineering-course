// Command demo runs a small day at the bank against your ledger: accounts opened, money
// moved, a transfer to a closed account compensated, a few legacy schema-1 events, and the
// read model printed twice, once built incrementally and once rebuilt by replay. The two
// must match. Use it while you build:
//
//	go run ./cmd/demo
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"reflect"
	"sort"

	"example.com/ledger"
)

type clearing struct{ failFor string }

func (c clearing) Settle(_ context.Context, id string, _ int64) error {
	if id == c.failFor {
		return errors.New("clearing house unavailable")
	}
	return nil
}

func main() {
	ctx := context.Background()
	st := ledger.NewStore()
	svc := ledger.NewService(st)
	orch := ledger.NewOrchestrator(3)
	check := func(what string, err error) {
		if err != nil {
			fmt.Printf("%-44s %v\n", what, err)
		} else {
			fmt.Printf("%-44s ok\n", what)
		}
	}

	check("open acc-1 (Ana, EUR)", svc.Open(ctx, "acc-1", "Ana", "EUR"))
	check("open acc-2 (Ben, EUR)", svc.Open(ctx, "acc-2", "Ben", "EUR"))
	check("open acc-3 (Ben, EUR)", svc.Open(ctx, "acc-3", "Ben", "EUR"))
	check("deposit 100.00 to acc-1", svc.Deposit(ctx, "acc-1", 10000, "dep-1"))
	check("same deposit again (same op id)", svc.Deposit(ctx, "acc-1", 10000, "dep-1"))
	check("withdraw 500.00 from acc-1", svc.Withdraw(ctx, "acc-1", 50000, ""))
	check("close acc-3", svc.Close(ctx, "acc-3"))
	check("transfer t1: 30.00 acc-1 -> acc-2", ledger.Transfer(ctx, orch, svc, clearing{}, "t1", "acc-1", "acc-2", 3000))
	check("transfer t2: 10.00 acc-1 -> acc-3 (closed)", ledger.Transfer(ctx, orch, svc, clearing{}, "t2", "acc-1", "acc-3", 1000))
	check("transfer t3: 5.00 acc-2 -> acc-1 (clearing down)", ledger.Transfer(ctx, orch, svc, clearing{failFor: "t3"}, "t3", "acc-2", "acc-1", 500))

	// an account written by the previous release, in schema 1
	legacy := func(typ string, v any) ledger.NewEvent {
		b, _ := json.Marshal(v)
		return ledger.NewEvent{Type: typ, SchemaVersion: 1, Data: b}
	}
	_, err := st.Append(ctx, "acc-legacy", 0,
		legacy(ledger.EventAccountOpened, ledger.OpenedV1{Owner: "Cy"}),
		legacy(ledger.EventMoneyDeposited, ledger.MoneyV1{Amount: 0.29}),
		legacy(ledger.EventMoneyDeposited, ledger.MoneyV1{Amount: 1.15}))
	check("append legacy schema-1 stream", err)

	for _, id := range []string{"acc-1", "acc-2", "acc-3", "acc-legacy"} {
		a, err := ledger.LoadAccount(ctx, st, id)
		fmt.Printf("  %-11s %+v %v\n", id, a, errOrEmpty(err))
	}

	p := ledger.NewProjection()
	all, err := st.ReadAll(ctx, 0, 0)
	check("read all events", err)
	for _, e := range all {
		if err := p.Apply(e); err != nil {
			check(fmt.Sprintf("apply %s v%d", e.StreamID, e.Version), err)
		}
	}
	inc := p.ReadModel()
	reb, rerr := ledger.Rebuild(ctx, st)
	check("rebuild by replay", rerr)
	show("incremental", inc)
	show("rebuilt", reb)
	if err != nil || rerr != nil {
		fmt.Println("RESULT: unfinished (errors above)")
		os.Exit(1)
	}
	if !reflect.DeepEqual(inc, reb) {
		fmt.Println("RESULT: the incremental read model and the replay differ")
		os.Exit(1)
	}
	fmt.Println("RESULT: incremental == replay (now run ../verify.sh)")
}

func errOrEmpty(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}

func show(name string, rm ledger.ReadModel) {
	fmt.Printf("%s read model:\n", name)
	ids := make([]string, 0, len(rm.Accounts))
	for id := range rm.Accounts {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	for _, id := range ids {
		fmt.Printf("  %+v\n", rm.Accounts[id])
	}
	fmt.Printf("  totals %v  owners %v\n", rm.TotalsByCurrency, rm.ByOwner)
}
