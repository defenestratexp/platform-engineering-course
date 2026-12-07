// A team that wants the 1.1.0 features.
package main

import (
	"context"
	"fmt"
	"time"

	shipit "go.example.com/shipit"
)

func main() {
	c, err := shipit.New("http://127.0.0.1:9", shipit.WithToken("t"),
		shipit.WithRetryPolicy(shipit.RetryPolicy{MaxRetries: 2, MaxBackoff: 2 * time.Second}))
	if err != nil {
		panic(err)
	}
	var _ func(context.Context, shipit.ListOptions) ([]shipit.Deployment, error) = c.ListDeployments
	_ = shipit.ListOptions{Service: "billing", Limit: 20}
	fmt.Println(shipit.Version)
}
