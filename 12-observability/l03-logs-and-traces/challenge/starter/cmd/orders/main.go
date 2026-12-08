// orders places an order: POST /orders {"order_id": "...", "items": ["sku", ...]}.
// It reserves every item with the inventory service, in parallel.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"sync"
	"syscall"
	"time"

	"example.com/orders/internal/logging"
	"example.com/orders/internal/tracing"
)

var (
	logger       *slog.Logger
	client       = &http.Client{Timeout: 5 * time.Second}
	inventoryURL string
)

func main() {
	addr := flag.String("addr", "127.0.0.1:8081", "listen address")
	flag.StringVar(&inventoryURL, "inventory", "http://127.0.0.1:8082", "inventory service base URL")
	flag.Parse()

	logger = logging.New("orders")
	shutdownTracing, err := tracing.Init("orders")
	if err != nil {
		logger.Error("tracing init failed", "err", err)
		os.Exit(1)
	}

	mux := http.NewServeMux()
	mux.Handle("POST /orders", tracing.Middleware("/orders", http.HandlerFunc(handleOrders)))
	run(*addr, mux)
	shutdownTracing()
}

type orderRequest struct {
	OrderID string   `json:"order_id"`
	Items   []string `json:"items"`
}

func handleOrders(w http.ResponseWriter, r *http.Request) {
	var req orderRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	logger.Info("placing order", "order_id", req.OrderID, "items", len(req.Items))

	var (
		wg       sync.WaitGroup
		mu       sync.Mutex
		reserved []string
		failed   error
	)
	for _, item := range req.Items {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if err := reserve(context.Background(), req.OrderID, item); err != nil {
				mu.Lock()
				failed = errors.Join(failed, err)
				mu.Unlock()
				return
			}
			mu.Lock()
			reserved = append(reserved, item)
			mu.Unlock()
		}()
	}
	wg.Wait()

	if failed != nil {
		logger.Error("reservation failed", "order_id", req.OrderID, "err", failed)
		http.Error(w, "could not reserve stock", http.StatusConflict)
		return
	}
	logger.Info("order placed", "order_id", req.OrderID)
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]any{"order_id": req.OrderID, "reserved": reserved})
}

// reserve asks the inventory service to hold one item for the order.
func reserve(ctx context.Context, orderID, item string) error {
	ctx, span := tracing.Start(ctx, "call inventory", tracing.Client)
	defer span.End()
	span.SetAttr("shop.item", item)

	body, _ := json.Marshal(map[string]string{"order_id": orderID, "item": item})
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, inventoryURL+"/reserve", bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	tracing.Inject(ctx, req.Header)
	logger.Info("reserving item", "order_id", orderID, "item", item)
	resp, err := client.Do(req)
	if err != nil {
		span.SetError(err.Error())
		return err
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		span.SetError(resp.Status)
		return fmt.Errorf("reserve %s: %s", item, resp.Status)
	}
	return nil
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
