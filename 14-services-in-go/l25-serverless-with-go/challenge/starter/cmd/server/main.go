// Command server receives order events that Pub/Sub pushes to it and records each one with
// the downstream records API. This is the first version, written in a hurry: it "works on
// my laptop". The contract it must meet is in ../../../README.md.
package main

import (
	"bytes"
	"encoding/json"
	"log"
	"net/http"
	"os"
	"time"
)

type orderEvent struct {
	OrderID     string `json:"order_id"`
	AmountCents int64  `json:"amount_cents"`
	Kind        string `json:"kind"`
}

type fraudModel struct {
	MaxRefundCents int64 `json:"max_refund_cents"`
}

func loadModel(base string) fraudModel {
	resp, err := http.Get(base + "/model")
	if err != nil {
		log.Fatal(err)
	}
	defer resp.Body.Close()
	var m fraudModel
	json.NewDecoder(resp.Body).Decode(&m)
	return m
}

func main() {
	downstream := os.Getenv("DOWNSTREAM_URL")
	model := loadModel(downstream) // load it once, up front, so requests are fast

	http.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		var push struct {
			Message struct {
				Data      []byte `json:"data"`
				MessageID string `json:"messageId"`
			} `json:"message"`
		}
		if err := json.NewDecoder(r.Body).Decode(&push); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		var ev orderEvent
		json.Unmarshal(push.Message.Data, &ev)

		// answer Pub/Sub straight away so it doesn't time out, then do the work
		w.WriteHeader(http.StatusNoContent)
		go func() {
			body, _ := json.Marshal(map[string]any{
				"message_id":   push.Message.MessageID,
				"order_id":     ev.OrderID,
				"kind":         ev.Kind,
				"amount_cents": ev.AmountCents,
				"flagged":      ev.Kind == "refund" && ev.AmountCents > model.MaxRefundCents,
			})
			client := &http.Client{Timeout: 30 * time.Second}
			resp, err := client.Post(downstream+"/records", "application/json", bytes.NewReader(body))
			if err != nil {
				log.Print(err)
				return
			}
			resp.Body.Close()
		}()
	})
	log.Fatal(http.ListenAndServe(":8080", nil))
}
