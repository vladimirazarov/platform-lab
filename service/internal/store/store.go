// Package store persists orders in PostgreSQL.
package store

import (
	"context"
	"errors"
	"time"
)

var ErrNotFound = errors.New("order not found")

// ErrUnavailable wraps failures to reach the database (connect errors, timeouts).
var ErrUnavailable = errors.New("database unavailable")

type Item struct {
	SKU            string `json:"sku"`
	Quantity       int    `json:"quantity"`
	UnitPriceCents int64  `json:"unit_price_cents"`
}

type Order struct {
	ID            string    `json:"id"`
	CustomerEmail string    `json:"customer_email"`
	Status        string    `json:"status"`
	TotalCents    int64     `json:"total_cents"`
	Currency      string    `json:"currency"`
	CreatedAt     time.Time `json:"created_at"`
	Items         []Item    `json:"items"`
}

// Cursor marks a position in the newest-first list (keyset pagination).
type Cursor struct {
	CreatedAt time.Time
	ID        string
}

type Store interface {
	Create(ctx context.Context, customerEmail, currency string, items []Item) (Order, error)
	Get(ctx context.Context, id string) (Order, error)
	// List returns up to limit orders older than after (or the newest ones if after is nil).
	List(ctx context.Context, limit int, after *Cursor) ([]Order, error)
}
