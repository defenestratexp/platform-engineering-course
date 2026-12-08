// gateway is the public entry point: GET /order?id=<order id>&items=<sku>,<sku>,...
// It asks the orders service to place the order and returns its answer.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"example.com/orders/internal/logging"
	"example.com/orders/internal/tracing"
)

var (
	logger *slog.Logger
	client = &http.Client{Timeout: 5 * time.Second}
)

func main() {
	addr := flag.String("addr", "127.0.0.1:8080", "listen address")
	ordersURL := flag.String("orders", "http://127.0.0.1:8081", "orders service base URL")
	flag.Parse()

	logger = logging.New("gateway")
	shutdownTracing, err := tracing.Init("gateway")
	if err != nil {
		logger.Error("tracing init failed", "err", err)
		os.Exit(1)
	}

	mux := http.NewServeMux()
	mux.Handle("GET /order", tracing.Middleware("/order", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		handleOrder(w, r, *ordersURL)
	})))
	run(*addr, mux)
	shutdownTracing()
}

func handleOrder(w http.ResponseWriter, r *http.Request, ordersURL string) {
	id := r.URL.Query().Get("id")
	items := strings.Split(r.URL.Query().Get("items"), ",")
	logger.Info("order requested", "order_id", id, "items", len(items))

	body, _ := json.Marshal(map[string]any{"order_id": id, "items": items})
	ctx, span := tracing.Start(r.Context(), "call orders", tracing.Client)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, ordersURL+"/orders", bytes.NewReader(body))
	if err != nil {
		span.End()
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	req.Header.Set("Content-Type", "application/json")
	tracing.Inject(r.Context(), req.Header)
	resp, err := client.Do(req)
	if err != nil {
		span.SetError(err.Error())
		span.End()
		logger.Error("orders call failed", "err", err)
		http.Error(w, "orders unavailable", http.StatusBadGateway)
		return
	}
	defer resp.Body.Close()
	span.SetAttr("http.response.status_code", resp.Status)
	span.End()

	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(resp.StatusCode)
	io.Copy(w, resp.Body)
	logger.Info("order answered", "order_id", id, "status", resp.StatusCode)
}

func run(addr string, h http.Handler) {
	srv := &http.Server{Addr: addr, Handler: h, ReadHeaderTimeout: 5 * time.Second}
	go func() {
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			logger.Error("listen failed", "err", err)
			os.Exit(1)
		}
	}()
	logger.Info("listening", "addr", addr)
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop
	logger.Info("shutting down")
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	srv.Shutdown(ctx)
}
