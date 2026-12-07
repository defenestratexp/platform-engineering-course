// A team that adopted v1.0.0. It uses the whole v1.0.0 API, so if it builds against a
// later v1, that release kept its promise. verify.sh upgrades it to your latest v1.
package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"time"

	shipit "go.example.com/shipit"
)

func main() {
	c, err := shipit.New("http://127.0.0.1:9",
		shipit.WithToken("t"), shipit.WithHTTPClient(http.DefaultClient),
		shipit.WithMaxRetries(0), shipit.WithUserAgent("consumer-v1"))
	if err != nil {
		panic(err)
	}
	var _ func(context.Context, string) (*shipit.Deployment, error) = c.GetDeployment
	var _ func(context.Context, shipit.DeploymentRequest) (*shipit.Deployment, error) = c.CreateDeployment
	_ = shipit.DeploymentRequest{Service: "s", Version: "v", Environment: "e", Strategy: "rolling"}
	d := shipit.Deployment{ID: "i", Service: "s", Version: "v", Environment: "e", Status: "x"}
	var _ time.Time = d.CreatedAt
	var ae error = &shipit.APIError{StatusCode: 404, Code: "c", Message: "m", RequestID: "r"}
	_ = errors.Is(ae, shipit.ErrNotFound)
	fmt.Println(shipit.Version)
}
