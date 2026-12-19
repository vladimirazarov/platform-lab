package store

import (
	"context"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

type Postgres struct {
	pool *pgxpool.Pool
}

func NewPostgres(pool *pgxpool.Pool) *Postgres { return &Postgres{pool: pool} }

func (p *Postgres) Create(ctx context.Context, email, currency string, items []Item) (Order, error) {
	var total int64
	for _, it := range items {
		total += int64(it.Quantity) * it.UnitPriceCents
	}
	var o Order
	err := pgx.BeginFunc(ctx, p.pool, func(tx pgx.Tx) error {
		err := tx.QueryRow(ctx, `
			INSERT INTO orders (customer_email, email, total_cents, currency)
			VALUES ($1, $1, $2, $3)
			RETURNING id, COALESCE(email, customer_email) AS customer_email, status, total_cents, currency, created_at`,
			email, total, currency,
		).Scan(&o.ID, &o.CustomerEmail, &o.Status, &o.TotalCents, &o.Currency, &o.CreatedAt)
		if err != nil {
			return err
		}
		rows := make([][]any, len(items))
		for i, it := range items {
			rows[i] = []any{o.ID, i + 1, it.SKU, it.Quantity, it.UnitPriceCents}
		}
		_, err = tx.CopyFrom(ctx, pgx.Identifier{"order_items"},
			[]string{"order_id", "line", "sku", "quantity", "unit_price_cents"},
			pgx.CopyFromRows(rows))
		return err
	})
	if err != nil {
		return Order{}, wrap("create order", err)
	}
	o.Items = items
	return o, nil
}

func (p *Postgres) Get(ctx context.Context, id string) (Order, error) {
	var o Order
	err := p.pool.QueryRow(ctx, `
		SELECT id, COALESCE(email, customer_email) AS customer_email, status, total_cents, currency, created_at
		FROM orders WHERE id = $1`, id,
	).Scan(&o.ID, &o.CustomerEmail, &o.Status, &o.TotalCents, &o.Currency, &o.CreatedAt)
	if errors.Is(err, pgx.ErrNoRows) || isInvalidUUID(err) {
		return Order{}, ErrNotFound
	}
	if err != nil {
		return Order{}, wrap("get order", err)
	}
	items, err := p.items(ctx, []string{o.ID})
	if err != nil {
		return Order{}, err
	}
	o.Items = items[o.ID]
	return o, nil
}

func (p *Postgres) List(ctx context.Context, limit int, after *Cursor) ([]Order, error) {
	var rows pgx.Rows
	var err error
	const cols = `id, COALESCE(email, customer_email) AS customer_email, status, total_cents, currency, created_at`
	if after == nil {
		rows, err = p.pool.Query(ctx, `SELECT `+cols+` FROM orders
			ORDER BY created_at DESC, id DESC LIMIT $1`, limit)
	} else {
		rows, err = p.pool.Query(ctx, `SELECT `+cols+` FROM orders
			WHERE (created_at, id) < ($1, $2)
			ORDER BY created_at DESC, id DESC LIMIT $3`, after.CreatedAt, after.ID, limit)
	}
	if err != nil {
		return nil, wrap("list orders", err)
	}
	orders, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (Order, error) {
		var o Order
		err := r.Scan(&o.ID, &o.CustomerEmail, &o.Status, &o.TotalCents, &o.Currency, &o.CreatedAt)
		return o, err
	})
	if err != nil {
		return nil, wrap("list orders", err)
	}
	ids := make([]string, len(orders))
	for i, o := range orders {
		ids[i] = o.ID
	}
	items, err := p.items(ctx, ids)
	if err != nil {
		return nil, err
	}
	for i := range orders {
		orders[i].Items = items[orders[i].ID]
	}
	return orders, nil
}

func (p *Postgres) items(ctx context.Context, ids []string) (map[string][]Item, error) {
	out := make(map[string][]Item, len(ids))
	if len(ids) == 0 {
		return out, nil
	}
	rows, err := p.pool.Query(ctx, `
		SELECT order_id, sku, quantity, unit_price_cents FROM order_items
		WHERE order_id = ANY($1::uuid[]) ORDER BY order_id, line`, ids)
	if err != nil {
		return nil, wrap("load items", err)
	}
	defer rows.Close()
	for rows.Next() {
		var id string
		var it Item
		if err := rows.Scan(&id, &it.SKU, &it.Quantity, &it.UnitPriceCents); err != nil {
			return nil, err
		}
		out[id] = append(out[id], it)
	}
	return out, rows.Err()
}

// wrap marks connection failures and timeouts as ErrUnavailable, so the API answers 503.
func wrap(op string, err error) error {
	var connErr *pgconn.ConnectError
	if errors.As(err, &connErr) || errors.Is(err, context.DeadlineExceeded) || pgconn.Timeout(err) {
		return fmt.Errorf("%s: %w: %w", op, ErrUnavailable, err)
	}
	return fmt.Errorf("%s: %w", op, err)
}

// isInvalidUUID: a malformed id is "not found", not a server error.
func isInvalidUUID(err error) bool {
	var pgErr *pgconn.PgError
	return errors.As(err, &pgErr) && pgErr.Code == "22P02"
}
