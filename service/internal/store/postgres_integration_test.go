//go:build integration

// Run with a real database:
//
//	TEST_DATABASE_URL=postgres://orders:orders@localhost:5432/orders?sslmode=disable go test -tags integration ./...
package store_test

import (
	"context"
	"io"
	"log/slog"
	"os"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/vladimirazarov/platform-lab/service/internal/migrate"
	"github.com/vladimirazarov/platform-lab/service/internal/store"
	"github.com/vladimirazarov/platform-lab/service/migrations"
)

func TestPostgresStore(t *testing.T) {
	url := os.Getenv("TEST_DATABASE_URL")
	if url == "" {
		t.Skip("TEST_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	log := slog.New(slog.NewTextHandler(io.Discard, nil))

	if _, err := migrate.Up(ctx, pool, migrations.FS, log); err != nil {
		t.Fatalf("first migrate: %v", err)
	}
	again, err := migrate.Up(ctx, pool, migrations.FS, log)
	if err != nil || len(again) != 0 {
		t.Fatalf("second migrate must be a no-op, applied %v, err %v", again, err)
	}

	st := store.NewPostgres(pool)
	items := []store.Item{{SKU: "A", Quantity: 2, UnitPriceCents: 150}, {SKU: "B", Quantity: 1, UnitPriceCents: 99}}
	created, err := st.Create(ctx, "it@example.com", "EUR", items)
	if err != nil {
		t.Fatal(err)
	}
	if created.TotalCents != 399 {
		t.Errorf("total = %d, want 399", created.TotalCents)
	}
	got, err := st.Get(ctx, created.ID)
	if err != nil || len(got.Items) != 2 || got.Items[0].SKU != "A" {
		t.Fatalf("get: %+v, %v", got, err)
	}
	if _, err := st.Get(ctx, "not-a-uuid"); err != store.ErrNotFound {
		t.Errorf("malformed id: err = %v, want ErrNotFound", err)
	}
	if _, err := st.Get(ctx, "00000000-0000-0000-0000-000000000000"); err != store.ErrNotFound {
		t.Errorf("missing id: err = %v, want ErrNotFound", err)
	}

	page1, err := st.List(ctx, 1, nil)
	if err != nil || len(page1) != 1 {
		t.Fatalf("list: %v, %v", page1, err)
	}
	page2, err := st.List(ctx, 1, &store.Cursor{CreatedAt: page1[0].CreatedAt, ID: page1[0].ID})
	if err != nil {
		t.Fatal(err)
	}
	if len(page2) == 1 && page2[0].ID == page1[0].ID {
		t.Error("second page repeats the first")
	}
}
