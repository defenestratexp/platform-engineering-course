package models

import (
	"errors"
	"testing"
)

func TestNoteModel(t *testing.T) {
	m := NoteModel{DB: testDB(t)}

	t.Run("get live note", func(t *testing.T) {
		n, err := m.ByID(1)
		if err != nil || n.Title != "live note" {
			t.Fatalf("Get(1) = %+v, %v", n, err)
		}
	})
	t.Run("expired note is not found", func(t *testing.T) {
		if _, err := m.ByID(2); !errors.Is(err, ErrNotFound) {
			t.Fatalf("Get(2) err = %v, want ErrNotFound", err)
		}
	})
	t.Run("insert then get", func(t *testing.T) {
		id, err := m.Create("new", "text", 7)
		if err != nil {
			t.Fatal(err)
		}
		n, err := m.ByID(id)
		if err != nil {
			t.Fatal(err)
		}
		if days := n.Expires.Sub(n.Created).Hours() / 24; days != 7 {
			t.Errorf("expires %v days after created, want 7", days)
		}
	})
	t.Run("latest skips expired", func(t *testing.T) {
		notes, err := m.Recent()
		if err != nil {
			t.Fatal(err)
		}
		for _, n := range notes {
			if n.ID == 2 {
				t.Error("Recent returned the expired note")
			}
		}
	})
}
