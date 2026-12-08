package models

import (
	"errors"
	"testing"
)

func TestUserModel(t *testing.T) {
	m := UserModel{DB: testDB(t)}

	if err := m.Create("Kim", "kim@example.com", "correct horse"); err != nil {
		t.Fatal(err)
	}
	t.Run("duplicate email", func(t *testing.T) {
		err := m.Create("Other", "kim@example.com", "whatever pass")
		if !errors.Is(err, ErrEmailTaken) {
			t.Fatalf("err = %v, want ErrEmailTaken", err)
		}
	})
	t.Run("authenticate", func(t *testing.T) {
		id, err := m.Authenticate("kim@example.com", "correct horse")
		if err != nil || id != 1 {
			t.Fatalf("Authenticate = %d, %v", id, err)
		}
	})
	t.Run("wrong password", func(t *testing.T) {
		if _, err := m.Authenticate("kim@example.com", "nope"); !errors.Is(err, ErrBadCredentials) {
			t.Fatalf("err = %v, want ErrBadCredentials", err)
		}
	})
	t.Run("unknown email", func(t *testing.T) {
		if _, err := m.Authenticate("who@example.com", "nope"); !errors.Is(err, ErrBadCredentials) {
			t.Fatalf("err = %v, want ErrBadCredentials", err)
		}
	})
	t.Run("exists", func(t *testing.T) {
		for id, want := range map[int]bool{1: true, 99: false} {
			got, err := m.Exists(id)
			if err != nil || got != want {
				t.Errorf("Exists(%d) = %v, %v; want %v", id, got, err, want)
			}
		}
	})
}
