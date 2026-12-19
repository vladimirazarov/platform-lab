// Package config reads the service configuration from environment variables.
package config

import (
	"fmt"
	"net/url"
	"os"
	"strconv"
	"time"
)

type Config struct {
	PublicAddr string // business API, routed by the Gateway
	AdminAddr  string // /metrics, /livez, /readyz; never routed by the Gateway

	DatabaseURL string

	// ShutdownDelay: after SIGTERM, keep serving while reporting not-ready, so the endpoint is
	// removed from load balancing before the listener closes.
	ShutdownDelay   time.Duration
	ShutdownTimeout time.Duration // upper bound for in-flight requests to finish

	// FaultErrorRate in [0,1]: share of business requests answered with 500 on purpose.
	// Used only by drills to ship a "bad release" through the normal pipeline.
	FaultErrorRate float64

	// StoreTimeout bounds the database work of one request.
	StoreTimeout time.Duration

	Version  string
	Revision string
}

func FromEnv() (Config, error) {
	c := Config{
		PublicAddr: env("PUBLIC_ADDR", ":8080"),
		AdminAddr:  env("ADMIN_ADDR", ":9090"),
	}

	c.DatabaseURL = os.Getenv("DATABASE_URL")
	if c.DatabaseURL == "" {
		u := url.URL{
			Scheme: "postgres",
			User:   url.UserPassword(env("DB_USER", "orders"), os.Getenv("DB_PASSWORD")),
			Host:   env("DB_HOST", "localhost") + ":" + env("DB_PORT", "5432"),
			Path:   "/" + env("DB_NAME", "orders"),
		}
		q := u.Query()
		q.Set("sslmode", env("DB_SSLMODE", "disable"))
		q.Set("application_name", "orders-api")
		// Fail a connection attempt after 2 s instead of the OS TCP timeout (minutes).
		q.Set("connect_timeout", env("DB_CONNECT_TIMEOUT", "2"))
		u.RawQuery = q.Encode()
		c.DatabaseURL = u.String()
	}

	var err error
	if c.ShutdownDelay, err = duration("SHUTDOWN_DELAY", 5*time.Second); err != nil {
		return c, err
	}
	if c.ShutdownTimeout, err = duration("SHUTDOWN_TIMEOUT", 20*time.Second); err != nil {
		return c, err
	}
	if c.StoreTimeout, err = duration("STORE_TIMEOUT", 2*time.Second); err != nil {
		return c, err
	}
	if v := os.Getenv("FAULT_ERROR_RATE"); v != "" {
		f, err := strconv.ParseFloat(v, 64)
		if err != nil || f < 0 || f > 1 {
			return c, fmt.Errorf("FAULT_ERROR_RATE must be a number in [0,1], got %q", v)
		}
		c.FaultErrorRate = f
	}
	return c, nil
}

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func duration(key string, def time.Duration) (time.Duration, error) {
	v := os.Getenv(key)
	if v == "" {
		return def, nil
	}
	d, err := time.ParseDuration(v)
	if err != nil {
		return 0, fmt.Errorf("%s: %w", key, err)
	}
	return d, nil
}
