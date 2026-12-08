package models

import (
	"context"
	"database/sql"
	"errors"
	"time"
)

// Note is one row of the notes table.
type Note struct {
	ID      int
	Title   string
	Body    string
	Created time.Time
	Expires time.Time
}

// NoteModel wraps the connection pool with the queries the app needs.
type NoteModel struct {
	DB *sql.DB
}

// queryTimeout bounds every statement, so a stuck database can't hold a
// request (and a pool connection) forever.
const queryTimeout = 3 * time.Second

// Create stores a note that expires the given number of days from now and
// returns its new ID.
func (m *NoteModel) Create(title, body string, days int) (int, error) {
	ctx, cancel := context.WithTimeout(context.Background(), queryTimeout)
	defer cancel()

	res, err := m.DB.ExecContext(ctx,
		`INSERT INTO notes (title, body, created, expires)
		 VALUES (?, ?, UTC_TIMESTAMP(), DATE_ADD(UTC_TIMESTAMP(), INTERVAL ? DAY))`,
		title, body, days)
	if err != nil {
		return 0, err
	}
	id, err := res.LastInsertId()
	if err != nil {
		return 0, err
	}
	return int(id), nil
}

// ByID returns one unexpired note, or ErrNotFound.
func (m *NoteModel) ByID(id int) (Note, error) {
	ctx, cancel := context.WithTimeout(context.Background(), queryTimeout)
	defer cancel()

	var n Note
	err := m.DB.QueryRowContext(ctx,
		`SELECT id, title, body, created, expires FROM notes
		 WHERE id = ? AND expires > UTC_TIMESTAMP()`, id).
		Scan(&n.ID, &n.Title, &n.Body, &n.Created, &n.Expires)
	if errors.Is(err, sql.ErrNoRows) {
		return Note{}, ErrNotFound
	}
	return n, err
}

// Recent returns up to ten unexpired notes, newest first.
func (m *NoteModel) Recent() ([]Note, error) {
	ctx, cancel := context.WithTimeout(context.Background(), queryTimeout)
	defer cancel()

	rows, err := m.DB.QueryContext(ctx,
		`SELECT id, title, body, created, expires FROM notes
		 WHERE expires > UTC_TIMESTAMP() ORDER BY id DESC LIMIT 10`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var notes []Note
	for rows.Next() {
		var n Note
		if err := rows.Scan(&n.ID, &n.Title, &n.Body, &n.Created, &n.Expires); err != nil {
			return nil, err
		}
		notes = append(notes, n)
	}
	// rows.Next stops on an error as well as at the end; only Err tells them apart.
	return notes, rows.Err()
}
