// Command orders-api serves the orders API, or applies database migrations.
//
//	orders-api serve     (default) business API on PUBLIC_ADDR, admin on ADMIN_ADDR
//	orders-api migrate   apply pending migrations and exit
//	orders-api version   print the build version
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/collectors"

	"github.com/vladimirazarov/platform-lab/service/internal/api"
	"github.com/vladimirazarov/platform-lab/service/internal/config"
	"github.com/vladimirazarov/platform-lab/service/internal/migrate"
	"github.com/vladimirazarov/platform-lab/service/internal/store"
	"github.com/vladimirazarov/platform-lab/service/migrations"
)

// Set at build time with -ldflags "-X main.version=... -X main.revision=...".
var (
	version  = "dev"
	revision = "unknown"
)

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil)).With("service", "orders-api", "version", version)
	cmd := "serve"
	if len(os.Args) > 1 {
		cmd = os.Args[1]
	}
	var err error
	switch cmd {
	case "serve":
		err = serve(log)
	case "migrate":
		err = runMigrate(log)
	case "version":
		fmt.Println(version, revision)
	default:
		err = fmt.Errorf("unknown command %q (serve, migrate, version)", cmd)
	}
	if err != nil {
		log.Error("exit", "err", err)
		os.Exit(1)
	}
}

func connect(ctx context.Context, cfg config.Config) (*pgxpool.Pool, error) {
	pc, err := pgxpool.ParseConfig(cfg.DatabaseURL)
	if err != nil {
		return nil, fmt.Errorf("database url: %w", err)
	}
	pc.MaxConns = 10
	return pgxpool.NewWithConfig(ctx, pc)
}

func runMigrate(log *slog.Logger) error {
	cfg, err := config.FromEnv()
	if err != nil {
		return err
	}
	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer cancel()
	pool, err := connect(ctx, cfg)
	if err != nil {
		return err
	}
	defer pool.Close()

	// The database may still be starting (first install, rebuild): wait up to 2 minutes.
	deadline := time.Now().Add(2 * time.Minute)
	for {
		err = pool.Ping(ctx)
		if err == nil || time.Now().After(deadline) || ctx.Err() != nil {
			break
		}
		log.Info("waiting for database", "err", err)
		time.Sleep(3 * time.Second)
	}
	if err != nil {
		return fmt.Errorf("database not reachable: %w", err)
	}
	applied, err := migrate.Up(ctx, pool, migrations.FS, log)
	if err != nil {
		return err
	}
	log.Info("migrations complete", "applied", len(applied))
	return nil
}

func serve(log *slog.Logger) error {
	cfg, err := config.FromEnv()
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()

	pool, err := connect(ctx, cfg)
	if err != nil {
		return err
	}
	defer pool.Close()

	reg := prometheus.NewRegistry()
	reg.MustRegister(collectors.NewGoCollector(), collectors.NewProcessCollector(collectors.ProcessCollectorOpts{}))
	srv := api.New(api.Options{
		Store:          store.NewPostgres(pool),
		Metrics:        api.NewMetrics(reg, version, revision),
		Logger:         log,
		FaultErrorRate: cfg.FaultErrorRate,
		StoreTimeout:   cfg.StoreTimeout,
	})
	if cfg.FaultErrorRate > 0 {
		log.Warn("fault injection enabled", "error_rate", cfg.FaultErrorRate)
	}

	public := &http.Server{Addr: cfg.PublicAddr, Handler: srv.Public(), ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 15 * time.Second, IdleTimeout: 60 * time.Second}
	admin := &http.Server{Addr: cfg.AdminAddr, Handler: srv.Admin(reg), ReadHeaderTimeout: 5 * time.Second}

	errc := make(chan error, 2)
	for _, s := range []*http.Server{public, admin} {
		go func() {
			log.Info("listening", "addr", s.Addr)
			if err := s.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
				errc <- err
			}
		}()
	}

	select {
	case err := <-errc:
		return err
	case <-ctx.Done():
	}

	// Graceful shutdown:
	// 1. report not-ready, keep serving for ShutdownDelay so the endpoint leaves every load balancer;
	// 2. stop accepting, let in-flight requests finish (at most ShutdownTimeout);
	// 3. close the database pool (deferred).
	log.Info("shutdown started", "delay", cfg.ShutdownDelay.String())
	srv.SetDraining()
	// No new keep-alive reuse: the proxy opens fresh connections to other pods instead of
	// racing a connection this pod is about to close.
	public.SetKeepAlivesEnabled(false)
	time.Sleep(cfg.ShutdownDelay)

	sctx, cancel := context.WithTimeout(context.Background(), cfg.ShutdownTimeout)
	defer cancel()
	err = public.Shutdown(sctx)
	// The admin server stops last, so the final counter values can still be scraped.
	_ = admin.Shutdown(sctx)
	log.Info("shutdown complete", "err", err)
	return err
}
