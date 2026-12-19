package config

import (
	"net/url"
	"testing"
	"time"
)

func TestFromEnvBuildsDSNWithConnectTimeout(t *testing.T) {
	t.Setenv("DATABASE_URL", "")
	t.Setenv("DB_HOST", "orders-db")
	t.Setenv("DB_USER", "orders")
	t.Setenv("DB_PASSWORD", "p@ss:word")
	t.Setenv("DB_NAME", "orders")
	c, err := FromEnv()
	if err != nil {
		t.Fatal(err)
	}
	u, err := url.Parse(c.DatabaseURL)
	if err != nil {
		t.Fatal(err)
	}
	if u.Host != "orders-db:5432" || u.Path != "/orders" {
		t.Errorf("host/path = %s%s", u.Host, u.Path)
	}
	if pw, _ := u.User.Password(); pw != "p@ss:word" {
		t.Errorf("password not escaped correctly: %q", pw)
	}
	if got := u.Query().Get("connect_timeout"); got != "2" {
		t.Errorf("connect_timeout = %q, want 2", got)
	}
	if c.StoreTimeout != 2*time.Second || c.ShutdownDelay != 5*time.Second {
		t.Errorf("defaults: store %s, shutdown delay %s", c.StoreTimeout, c.ShutdownDelay)
	}
}

func TestFromEnvRejectsInvalidFaultRate(t *testing.T) {
	for _, v := range []string{"-0.1", "1.5", "abc"} {
		t.Setenv("FAULT_ERROR_RATE", v)
		if _, err := FromEnv(); err == nil {
			t.Errorf("FAULT_ERROR_RATE=%q accepted", v)
		}
	}
	t.Setenv("FAULT_ERROR_RATE", "0.5")
	c, err := FromEnv()
	if err != nil || c.FaultErrorRate != 0.5 {
		t.Errorf("0.5: %v, %v", c.FaultErrorRate, err)
	}
}
