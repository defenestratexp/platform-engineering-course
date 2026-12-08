package models

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/go-sql-driver/mysql"
	"golang.org/x/crypto/bcrypt"
)

// User is one row of the users table.
type User struct {
	ID             int
	Name           string
	Email          string
	HashedPassword []byte
	Created        time.Time
}

// UserModel wraps the connection pool with the account queries.
type UserModel struct {
	DB *sql.DB
}

// bcryptCost is the work factor: each +1 doubles the time a hash takes, for
// us and for anyone trying to crack a stolen one.
const bcryptCost = 12

// mysqlDuplicateKey is MySQL's error number for a unique-index violation.
const mysqlDuplicateKey = 1062

// Create adds an account. The unique index on email decides duplicates,
// so two simultaneous signups can't both win.
func (m *UserModel) Create(name, email, password string) error {
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcryptCost)
	if err != nil {
		return err
	}

	ctx, cancel := context.WithTimeout(context.Background(), queryTimeout)
	defer cancel()
	_, err = m.DB.ExecContext(ctx,
		`INSERT INTO users (name, email, hashed_password, created)
		 VALUES (?, ?, ?, UTC_TIMESTAMP())`, name, email, string(hash))
	var myErr *mysql.MySQLError
	if errors.As(err, &myErr) && myErr.Number == mysqlDuplicateKey {
		return ErrEmailTaken
	}
	return err
}

// Authenticate returns the account ID for a correct email and password, and
// ErrBadCredentials for anything else.
func (m *UserModel) Authenticate(email, password string) (int, error) {
	ctx, cancel := context.WithTimeout(context.Background(), queryTimeout)
	defer cancel()

	var id int
	var hash []byte
	err := m.DB.QueryRowContext(ctx,
		`SELECT id, hashed_password FROM users WHERE email = ?`, email).Scan(&id, &hash)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, ErrBadCredentials
	} else if err != nil {
		return 0, err
	}

	err = bcrypt.CompareHashAndPassword(hash, []byte(password))
	if errors.Is(err, bcrypt.ErrMismatchedHashAndPassword) {
		return 0, ErrBadCredentials
	} else if err != nil {
		return 0, err
	}
	return id, nil
}

// Exists reports whether an account with this ID is still there.
func (m *UserModel) Exists(id int) (bool, error) {
	ctx, cancel := context.WithTimeout(context.Background(), queryTimeout)
	defer cancel()

	var ok bool
	err := m.DB.QueryRowContext(ctx,
		`SELECT EXISTS(SELECT 1 FROM users WHERE id = ?)`, id).Scan(&ok)
	return ok, err
}

// ByID returns one account without its password hash, or ErrNotFound.
func (m *UserModel) ByID(id int) (User, error) {
	ctx, cancel := context.WithTimeout(context.Background(), queryTimeout)
	defer cancel()

	var u User
	err := m.DB.QueryRowContext(ctx,
		`SELECT id, name, email, created FROM users WHERE id = ?`, id).
		Scan(&u.ID, &u.Name, &u.Email, &u.Created)
	if errors.Is(err, sql.ErrNoRows) {
		return User{}, ErrNotFound
	}
	return u, err
}

// ChangePassword replaces the password after checking the current one. A
// wrong current password gives ErrBadCredentials.
func (m *UserModel) ChangePassword(id int, current, next string) error {
	ctx, cancel := context.WithTimeout(context.Background(), queryTimeout)
	defer cancel()

	var hash []byte
	err := m.DB.QueryRowContext(ctx, `SELECT hashed_password FROM users WHERE id = ?`, id).Scan(&hash)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrNotFound
	} else if err != nil {
		return err
	}
	if err := bcrypt.CompareHashAndPassword(hash, []byte(current)); err != nil {
		if errors.Is(err, bcrypt.ErrMismatchedHashAndPassword) {
			return ErrBadCredentials
		}
		return err
	}

	newHash, err := bcrypt.GenerateFromPassword([]byte(next), bcryptCost)
	if err != nil {
		return err
	}
	_, err = m.DB.ExecContext(ctx, `UPDATE users SET hashed_password = ? WHERE id = ?`, string(newHash), id)
	return err
}
