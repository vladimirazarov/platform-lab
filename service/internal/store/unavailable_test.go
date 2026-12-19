package store_test

import (
	"context"
	"errors"
	"net"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/vladimirazarov/platform-lab/service/internal/store"
)

// A database that cannot be reached must surface as ErrUnavailable (the API answers 503), not as
// a generic error or a hang. Runs without a database: it dials a port nobody listens on, and a
// listener that accepts but never answers.
func TestUnreachableDatabaseIsUnavailable(t *testing.T) {
	refused := freeAddr(t)

	silent, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = silent.Close() }()
	go func() {
		for {
			c, err := silent.Accept()
			if err != nil {
				return
			}
			defer func() { _ = c.Close() }() // hold the connection open, never speak
		}
	}()

	for name, addr := range map[string]string{"connection refused": refused, "server silent": silent.Addr().String()} {
		t.Run(name, func(t *testing.T) {
			pool, err := pgxpool.New(context.Background(), "postgres://u:p@"+addr+"/db?sslmode=disable&connect_timeout=1")
			if err != nil {
				t.Fatal(err)
			}
			defer pool.Close()
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			start := time.Now()
			_, err = store.NewPostgres(pool).Get(ctx, "00000000-0000-0000-0000-000000000001")
			if !errors.Is(err, store.ErrUnavailable) {
				t.Fatalf("err = %v, want ErrUnavailable", err)
			}
			if d := time.Since(start); d > 2500*time.Millisecond {
				t.Errorf("took %s, want the connect timeout to end it", d)
			}
		})
	}
}

func freeAddr(t *testing.T) string {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := l.Addr().String()
	_ = l.Close()
	return addr
}
