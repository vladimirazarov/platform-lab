package api

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/vladimirazarov/platform-lab/service/internal/store"
)

type memStore struct {
	mu     sync.Mutex
	orders []store.Order
	fail   error
	delay  time.Duration // Get waits this long or until its context ends
}

func (m *memStore) Create(_ context.Context, email, currency string, items []store.Item) (store.Order, error) {
	if m.fail != nil {
		return store.Order{}, m.fail
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	var total int64
	for _, it := range items {
		total += int64(it.Quantity) * it.UnitPriceCents
	}
	o := store.Order{
		ID: "00000000-0000-0000-0000-00000000000" + string(rune('1'+len(m.orders))), CustomerEmail: email,
		Status: "created", TotalCents: total, Currency: currency, CreatedAt: time.Now(), Items: items,
	}
	m.orders = append(m.orders, o)
	return o, nil
}

func (m *memStore) Get(ctx context.Context, id string) (store.Order, error) {
	if m.delay > 0 {
		select {
		case <-time.After(m.delay):
		case <-ctx.Done():
			return store.Order{}, ctx.Err()
		}
	}
	if m.fail != nil {
		return store.Order{}, m.fail
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, o := range m.orders {
		if o.ID == id {
			return o, nil
		}
	}
	return store.Order{}, store.ErrNotFound
}

func (m *memStore) List(_ context.Context, limit int, _ *store.Cursor) ([]store.Order, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if limit > len(m.orders) {
		limit = len(m.orders)
	}
	return append([]store.Order(nil), m.orders[:limit]...), nil
}

func newTestServer(t *testing.T, st store.Store, faultRate float64, random func() float64) (*Server, *prometheus.Registry) {
	t.Helper()
	reg := prometheus.NewRegistry()
	s := New(Options{
		Store: st, Metrics: NewMetrics(reg, "test", "abc"), Logger: slog.New(slog.NewTextHandler(io.Discard, nil)),
		FaultErrorRate: faultRate, Random: random, StoreTimeout: 50 * time.Millisecond,
	})
	return s, reg
}

func do(h http.Handler, method, path, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

const validOrder = `{"customer_email":"ana@example.com","items":[{"sku":"SKU-1","quantity":2,"unit_price_cents":1299},{"sku":"SKU-2","quantity":1,"unit_price_cents":500}]}`

func TestCreateAndGetOrder(t *testing.T) {
	s, reg := newTestServer(t, &memStore{}, 0, nil)
	h := s.Public()

	rec := do(h, http.MethodPost, "/orders", validOrder)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: status %d, body %s", rec.Code, rec.Body)
	}
	var o store.Order
	if err := json.Unmarshal(rec.Body.Bytes(), &o); err != nil {
		t.Fatal(err)
	}
	if o.TotalCents != 2*1299+500 {
		t.Errorf("total_cents = %d, want %d", o.TotalCents, 2*1299+500)
	}
	if o.Currency != "EUR" {
		t.Errorf("currency defaults to EUR, got %q", o.Currency)
	}
	if got := rec.Header().Get("Location"); got != "/orders/"+o.ID {
		t.Errorf("Location = %q", got)
	}

	rec = do(h, http.MethodGet, "/orders/"+o.ID, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("get: status %d", rec.Code)
	}
	if n := testutil.ToFloat64(s.metrics.ordersCreated); n != 1 {
		t.Errorf("orders_created_total = %v, want 1", n)
	}
	// 6 pre-created error series (3 routes x 500/503) + create 201 + get 200.
	if n := testutil.CollectAndCount(reg, "http_requests_total"); n != 8 {
		t.Errorf("http_requests_total series = %d, want 8", n)
	}
}

func TestCreateOrderValidation(t *testing.T) {
	s, _ := newTestServer(t, &memStore{}, 0, nil)
	h := s.Public()
	cases := map[string]struct {
		body string
		want int
	}{
		"not json":         {`{`, http.StatusBadRequest},
		"unknown field":    {`{"customer_email":"a@b.c","items":[{"sku":"x","quantity":1,"unit_price_cents":1}],"x":1}`, http.StatusBadRequest},
		"bad email":        {`{"customer_email":"nope","items":[{"sku":"x","quantity":1,"unit_price_cents":1}]}`, http.StatusUnprocessableEntity},
		"no items":         {`{"customer_email":"a@b.c","items":[]}`, http.StatusUnprocessableEntity},
		"zero quantity":    {`{"customer_email":"a@b.c","items":[{"sku":"x","quantity":0,"unit_price_cents":1}]}`, http.StatusUnprocessableEntity},
		"negative price":   {`{"customer_email":"a@b.c","items":[{"sku":"x","quantity":1,"unit_price_cents":-1}]}`, http.StatusUnprocessableEntity},
		"lowercase currcy": {`{"customer_email":"a@b.c","currency":"eur","items":[{"sku":"x","quantity":1,"unit_price_cents":1}]}`, http.StatusUnprocessableEntity},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			if rec := do(h, http.MethodPost, "/orders", tc.body); rec.Code != tc.want {
				t.Errorf("status %d, want %d (body %s)", rec.Code, tc.want, rec.Body)
			}
		})
	}
}

func TestGetMissingOrderIs404(t *testing.T) {
	s, _ := newTestServer(t, &memStore{}, 0, nil)
	if rec := do(s.Public(), http.MethodGet, "/orders/does-not-exist", ""); rec.Code != http.StatusNotFound {
		t.Errorf("status %d, want 404", rec.Code)
	}
}

func TestListOrdersPagination(t *testing.T) {
	st := &memStore{}
	s, _ := newTestServer(t, st, 0, nil)
	h := s.Public()
	for range 3 {
		do(h, http.MethodPost, "/orders", validOrder)
	}
	rec := do(h, http.MethodGet, "/orders?limit=2", "")
	var resp listResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if len(resp.Orders) != 2 || resp.NextCursor == "" {
		t.Fatalf("got %d orders, cursor %q; want 2 and a cursor", len(resp.Orders), resp.NextCursor)
	}
	c, err := decodeCursor(resp.NextCursor)
	if err != nil || c.ID != resp.Orders[1].ID {
		t.Errorf("cursor does not point at the last order: %+v, %v", c, err)
	}
	if rec := do(h, http.MethodGet, "/orders?limit=0", ""); rec.Code != http.StatusBadRequest {
		t.Errorf("limit=0: status %d, want 400", rec.Code)
	}
	if rec := do(h, http.MethodGet, "/orders?cursor=bm90LWEtY3Vyc29y", ""); rec.Code != http.StatusBadRequest {
		t.Errorf("bad cursor: status %d, want 400", rec.Code)
	}
}

func TestStoreFailureIs500AndCountedAsError(t *testing.T) {
	s, reg := newTestServer(t, &memStore{fail: io.ErrUnexpectedEOF}, 0, nil)
	if rec := do(s.Public(), http.MethodPost, "/orders", validOrder); rec.Code != http.StatusInternalServerError {
		t.Fatalf("status %d, want 500", rec.Code)
	}
	got := testutil.ToFloat64(s.metrics.requests.WithLabelValues("create_order", "POST", "500"))
	if got != 1 {
		t.Errorf("5xx counter = %v, want 1", got)
	}
	_ = reg
}

func TestFaultInjection(t *testing.T) {
	// random() below the rate -> injected 500; above -> normal handling.
	vals := []float64{0.1, 0.9}
	i := 0
	s, _ := newTestServer(t, &memStore{}, 0.5, func() float64 { v := vals[i%len(vals)]; i++; return v })
	h := s.Public()
	if rec := do(h, http.MethodPost, "/orders", validOrder); rec.Code != http.StatusInternalServerError {
		t.Errorf("first request: status %d, want injected 500", rec.Code)
	}
	if rec := do(h, http.MethodPost, "/orders", validOrder); rec.Code != http.StatusCreated {
		t.Errorf("second request: status %d, want 201", rec.Code)
	}
}

func TestReadinessFailsWhileDraining(t *testing.T) {
	s, reg := newTestServer(t, &memStore{}, 0, nil)
	admin := s.Admin(reg)
	if rec := do(admin, http.MethodGet, "/readyz", ""); rec.Code != http.StatusOK {
		t.Fatalf("ready before drain: %d", rec.Code)
	}
	s.SetDraining()
	if rec := do(admin, http.MethodGet, "/readyz", ""); rec.Code != http.StatusServiceUnavailable {
		t.Errorf("ready while draining: %d, want 503", rec.Code)
	}
	if rec := do(admin, http.MethodGet, "/livez", ""); rec.Code != http.StatusOK {
		t.Errorf("live while draining: %d, want 200", rec.Code)
	}
	if rec := do(admin, http.MethodGet, "/metrics", ""); rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "orders_api_build_info") {
		t.Errorf("metrics endpoint: %d", rec.Code)
	}
}

func TestRequestIDIsPropagated(t *testing.T) {
	s, _ := newTestServer(t, &memStore{}, 0, nil)
	req := httptest.NewRequest(http.MethodGet, "/orders", nil)
	req.Header.Set("X-Request-Id", "abc123")
	rec := httptest.NewRecorder()
	s.Public().ServeHTTP(rec, req)
	if got := rec.Header().Get("X-Request-Id"); got != "abc123" {
		t.Errorf("X-Request-Id = %q", got)
	}
}

// The status a store failure becomes decides whether the SLI sees it: 5xx counts, 499 does not.
func TestStoreErrorStatusMapping(t *testing.T) {
	cases := map[string]struct {
		store        *memStore
		cancelClient bool
		want         int
	}{
		"database unavailable":         {&memStore{fail: fmt.Errorf("get order: %w: dial refused", store.ErrUnavailable)}, false, http.StatusServiceUnavailable},
		"database slower than timeout": {&memStore{delay: time.Second}, false, http.StatusServiceUnavailable},
		"other failure":                {&memStore{fail: io.ErrUnexpectedEOF}, false, http.StatusInternalServerError},
		"client went away":             {&memStore{delay: time.Second}, true, 499},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			s, _ := newTestServer(t, tc.store, 0, nil)
			ctx, cancel := context.WithCancel(context.Background())
			if tc.cancelClient {
				cancel()
			} else {
				defer cancel()
			}
			req := httptest.NewRequest(http.MethodGet, "/orders/x", nil).WithContext(ctx)
			rec := httptest.NewRecorder()
			s.Public().ServeHTTP(rec, req)
			if rec.Code != tc.want {
				t.Errorf("status %d, want %d", rec.Code, tc.want)
			}
		})
	}
}
