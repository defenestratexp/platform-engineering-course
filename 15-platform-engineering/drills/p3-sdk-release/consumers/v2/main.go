// A team on v2.
package main

import (
	"context"
	"fmt"
	"time"

	shipit "go.example.com/shipit/v2"
)

func main() {
	c, err := shipit.New("http://127.0.0.1:9", shipit.WithToken("t"),
		shipit.WithRetryPolicy(shipit.RetryPolicy{MaxRetries: 2, MaxBackoff: time.Second}))
	if err != nil {
		panic(err)
	}
	var _ func(context.Context, string) (*shipit.Deployment, error) = c.GetDeployment
	var _ func(context.Context, shipit.DeploymentRequest) (*shipit.Deployment, error) = c.CreateDeployment
	var _ func(context.Context, shipit.ListOptions) ([]shipit.Deployment, error) = c.ListDeployments
	fmt.Println(shipit.Version)
}
