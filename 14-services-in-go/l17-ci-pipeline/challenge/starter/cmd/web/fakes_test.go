package main

import (
	"time"

	"example.com/notebin/internal/models"
)

// fakeNotes is an in-memory noteStore with one known note, ID 1.
type fakeNotes struct{}

var knownNote = models.Note{
	ID:      1,
	Title:   "Restart the queue worker",
	Body:    "systemctl restart worker@queue",
	Created: time.Date(2026, 3, 14, 9, 30, 0, 0, time.UTC),
	Expires: time.Date(2036, 3, 14, 9, 30, 0, 0, time.UTC),
}

func (fakeNotes) Create(title, body string, days int) (int, error) { return 2, nil }

func (fakeNotes) ByID(id int) (models.Note, error) {
	if id == knownNote.ID {
		return knownNote, nil
	}
	return models.Note{}, models.ErrNotFound
}

func (fakeNotes) Recent() ([]models.Note, error) { return []models.Note{knownNote}, nil }

// fakeUsers knows one account, ID 1, and treats one address as taken.
type fakeUsers struct{}

const (
	fakeEmail    = "kim@example.com"
	fakePassword = "hunter2hunter2"
	takenEmail   = "taken@example.com"
)

func (fakeUsers) Create(name, email, password string) error {
	if email == takenEmail {
		return models.ErrEmailTaken
	}
	return nil
}

func (fakeUsers) Authenticate(email, password string) (int, error) {
	if email == fakeEmail && password == fakePassword {
		return 1, nil
	}
	return 0, models.ErrBadCredentials
}

func (fakeUsers) Exists(id int) (bool, error) { return id == 1, nil }

func (fakeUsers) ByID(id int) (models.User, error) {
	if id != 1 {
		return models.User{}, models.ErrNotFound
	}
	return models.User{ID: 1, Name: "Kim", Email: fakeEmail, Created: knownNote.Created}, nil
}

func (fakeUsers) ChangePassword(id int, current, next string) error {
	if current != fakePassword {
		return models.ErrBadCredentials
	}
	return nil
}
