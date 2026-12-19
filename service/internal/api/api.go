// Package api serves the orders business API and the admin endpoints.
package api

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log/slog"
	mrand "math/rand/v2"
	"net/http"
	"net/mail"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promhttp"

	"github.com/vladimirazarov/platform-lab/service/internal/store"
)

const (
	maxItems     = 100
	maxBodyBytes = 64 << 10
	defaultLimit = 20
	maxLimit     = 100
)

type Server struct {
	store   store.Store
	metrics *Metrics
	log     *slog.Logger

	faultErrorRate float64
	random         func() float64
	storeTimeout   time.Duration

	draining atomic.Bool
}

type Options struct {
	Store          store.Store
	Metrics        *Metrics
	Logger         *slog.Logger
	FaultErrorRate float64
	// Random returns a float in [0,1). Defaults to math/rand/v2; tests replace it.
	Random func() float64
	// StoreTimeout bounds every database call of one request (default 2 s). A database that
	// does not answer becomes a fast 503, counted by the SLI, instead of a hung request.
	StoreTimeout time.Duration
}

func New(o Options) *Server {
	s := &Server{store: o.Store, metrics: o.Metrics, log: o.Logger, faultErrorRate: o.FaultErrorRate, random: o.Random}
	if s.random == nil {
		s.random = mrand.Float64
	}
	s.storeTimeout = o.StoreTimeout
	if s.storeTimeout <= 0 {
		s.storeTimeout = 2 * time.Second
	}
	return s
}

// SetDraining makes /readyz fail so the pod leaves load balancing before shutdown.
func (s *Server) SetDraining() { s.draining.Store(true) }

// Public returns the business API handler.
func (s *Server) Public() http.Handler {
	mux := http.NewServeMux()
	mux.Handle("POST /orders", s.metrics.instrument("create_order", http.MethodPost, s.fault(http.HandlerFunc(s.createOrder))))
	mux.Handle("GET /orders/{id}", s.metrics.instrument("get_order", http.MethodGet, s.fault(http.HandlerFunc(s.getOrder))))
	mux.Handle("GET /orders", s.metrics.instrument("list_orders", http.MethodGet, s.fault(http.HandlerFunc(s.listOrders))))
	return s.logRequests(mux)
}

// Admin returns the handler for metrics and probes.
func (s *Server) Admin(gatherer prometheus.Gatherer) http.Handler {
	mux := http.NewServeMux()
	mux.Handle("GET /metrics", promhttp.HandlerFor(gatherer, promhttp.HandlerOpts{}))
	// Liveness: the process can serve HTTP. Never checks dependencies, so a database outage
	// does not make Kubernetes restart every pod.
	mux.HandleFunc("GET /livez", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok\n"))
	})
	// Readiness: this pod should receive traffic. False only while draining. Database errors are
	// returned to clients as 5xx and counted by the SLI instead of hiding the pod.
	mux.HandleFunc("GET /readyz", func(w http.ResponseWriter, _ *http.Request) {
		if s.draining.Load() {
			http.Error(w, "draining", http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok\n"))
	})
	return mux
}

func (s *Server) fault(next http.Handler) http.Handler {
	if s.faultErrorRate <= 0 {
		return next
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if s.random() < s.faultErrorRate {
			writeError(w, http.StatusInternalServerError, "injected fault")
			return
		}
		next.ServeHTTP(w, r)
	})
}

type createRequest struct {
	CustomerEmail string       `json:"customer_email"`
	Currency      string       `json:"currency"`
	Items         []store.Item `json:"items"`
}

func (s *Server) createOrder(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	var req createRequest
	if err := dec.Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON body: "+err.Error())
		return
	}
	if msg := validate(&req); msg != "" {
		writeError(w, http.StatusUnprocessableEntity, msg)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), s.storeTimeout)
	defer cancel()
	o, err := s.store.Create(ctx, req.CustomerEmail, req.Currency, req.Items)
	if err != nil {
		s.serverError(w, r, err)
		return
	}
	s.metrics.ordersCreated.Inc()
	w.Header().Set("Location", "/orders/"+o.ID)
	writeJSON(w, http.StatusCreated, o)
}

func validate(req *createRequest) string {
	if _, err := mail.ParseAddress(req.CustomerEmail); err != nil || strings.ContainsAny(req.CustomerEmail, "<> ") {
		return "customer_email must be a plain e-mail address"
	}
	if req.Currency == "" {
		req.Currency = "EUR"
	}
	if len(req.Currency) != 3 || strings.ToUpper(req.Currency) != req.Currency {
		return "currency must be a 3-letter upper-case ISO 4217 code"
	}
	if len(req.Items) == 0 || len(req.Items) > maxItems {
		return "items must contain 1 to 100 entries"
	}
	for i, it := range req.Items {
		switch {
		case strings.TrimSpace(it.SKU) == "":
			return "items[" + strconv.Itoa(i) + "].sku is required"
		case it.Quantity < 1 || it.Quantity > 1000:
			return "items[" + strconv.Itoa(i) + "].quantity must be 1..1000"
		case it.UnitPriceCents < 0 || it.UnitPriceCents > 100_000_000:
			return "items[" + strconv.Itoa(i) + "].unit_price_cents must be 0..100000000"
		}
	}
	return ""
}

func (s *Server) getOrder(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), s.storeTimeout)
	defer cancel()
	o, err := s.store.Get(ctx, r.PathValue("id"))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "order not found")
		return
	}
	if err != nil {
		s.serverError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, o)
}

type listResponse struct {
	Orders     []store.Order `json:"orders"`
	NextCursor string        `json:"next_cursor,omitempty"`
}

func (s *Server) listOrders(w http.ResponseWriter, r *http.Request) {
	limit := defaultLimit
	if v := r.URL.Query().Get("limit"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > maxLimit {
			writeError(w, http.StatusBadRequest, "limit must be 1..100")
			return
		}
		limit = n
	}
	var after *store.Cursor
	if v := r.URL.Query().Get("cursor"); v != "" {
		c, err := decodeCursor(v)
		if err != nil {
			writeError(w, http.StatusBadRequest, "invalid cursor")
			return
		}
		after = &c
	}
	ctx, cancel := context.WithTimeout(r.Context(), s.storeTimeout)
	defer cancel()
	orders, err := s.store.List(ctx, limit, after)
	if err != nil {
		s.serverError(w, r, err)
		return
	}
	resp := listResponse{Orders: orders}
	if resp.Orders == nil {
		resp.Orders = []store.Order{}
	}
	if len(orders) == limit {
		last := orders[len(orders)-1]
		resp.NextCursor = encodeCursor(store.Cursor{CreatedAt: last.CreatedAt, ID: last.ID})
	}
	writeJSON(w, http.StatusOK, resp)
}

func encodeCursor(c store.Cursor) string {
	return base64.RawURLEncoding.EncodeToString([]byte(c.CreatedAt.UTC().Format(time.RFC3339Nano) + "|" + c.ID))
}

func decodeCursor(s string) (store.Cursor, error) {
	raw, err := base64.RawURLEncoding.DecodeString(s)
	if err != nil {
		return store.Cursor{}, err
	}
	ts, id, ok := strings.Cut(string(raw), "|")
	if !ok {
		return store.Cursor{}, errors.New("malformed cursor")
	}
	t, err := time.Parse(time.RFC3339Nano, ts)
	if err != nil {
		return store.Cursor{}, err
	}
	return store.Cursor{CreatedAt: t, ID: id}, nil
}

// serverError maps a store failure to a status code:
//
//	client went away (its own context ended)       -> 499, not an error of the service
//	database unavailable or slower than the budget -> 503
//	anything else                                   -> 500
//
// 503 and 500 both count against the SLI; 499 does not, because nobody waited for the answer.
func (s *Server) serverError(w http.ResponseWriter, r *http.Request, err error) {
	if r.Context().Err() != nil {
		writeError(w, 499, "client closed request")
		return
	}
	status := http.StatusInternalServerError
	if errors.Is(err, store.ErrUnavailable) || errors.Is(err, context.DeadlineExceeded) {
		status = http.StatusServiceUnavailable
	}
	s.log.ErrorContext(r.Context(), "request failed", "status", status, "err", err, "request_id", w.Header().Get("X-Request-Id"))
	writeError(w, status, http.StatusText(status))
}

func (s *Server) logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		id := r.Header.Get("X-Request-Id")
		if id == "" || len(id) > 64 {
			id = newRequestID()
		}
		w.Header().Set("X-Request-Id", id)
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r)
		s.log.Info("request",
			"request_id", id,
			"method", r.Method,
			"path", r.URL.Path,
			"status", rec.status,
			"duration_ms", float64(time.Since(start).Microseconds())/1000,
		)
	})
}

func newRequestID() string {
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}
