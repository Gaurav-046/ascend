// Package api wires the HTTP router, middleware and handlers for Ascend.
package api

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/jackc/pgx/v5/pgxpool"

	"ascend/backend/internal/auth"
	"ascend/backend/internal/config"
)

// Server holds the dependencies shared by all handlers.
type Server struct {
	Cfg      *config.Config
	DB       *pgxpool.Pool
	Refresh  *auth.RefreshStore
	Supabase *auth.SupabaseClient
	HTTP     *http.Client
	Stripe   *stripeClient
	AdMob    *admobVerifier
	Log      *slog.Logger
	Limiter  *ipLimiter
}

// New builds a Server. It does not touch the network.
func New(cfg *config.Config, db *pgxpool.Pool, log *slog.Logger) *Server {
	hc := &http.Client{Timeout: 15 * time.Second}
	if log == nil {
		log = slog.Default()
	}
	return &Server{
		Cfg:      cfg,
		DB:       db,
		Refresh:  &auth.RefreshStore{DB: db},
		Supabase: &auth.SupabaseClient{BaseURL: cfg.SupabaseURL, AnonKey: cfg.SupabaseAnonKey, HTTP: hc},
		HTTP:     hc,
		Stripe:   &stripeClient{SecretKey: cfg.StripeSecretKey, HTTP: hc},
		AdMob:    newAdMobVerifier(hc),
		Log:      log,
		Limiter:  newIPLimiter(),
	}
}

// Router returns the full HTTP handler.
func (s *Server) Router() http.Handler {
	r := chi.NewRouter()
	r.Use(middleware.RequestID)
	r.Use(s.recoverer)
	r.Use(s.accessLog)
	r.Use(s.cors)
	r.Use(s.globalRateLimit)

	r.NotFound(func(w http.ResponseWriter, r *http.Request) {
		writeError(w, r, http.StatusNotFound, "not_found", "Route not found.", nil)
	})
	r.MethodNotAllowed(func(w http.ResponseWriter, r *http.Request) {
		writeError(w, r, http.StatusMethodNotAllowed, "method_not_allowed", "Method not allowed.", nil)
	})

	r.Get("/healthz", s.handleHealthz)
	r.Get("/readyz", s.handleReadyz)

	r.Route("/v1", func(r chi.Router) {
		// Public auth endpoints
		r.With(s.limitByIP("auth", 30, time.Minute)).Post("/auth/register", s.handleRegister)
		r.With(s.limitByIP("auth", 30, time.Minute)).Post("/auth/login", s.handleLogin)
		r.With(s.limitByIP("auth", 30, time.Minute)).Post("/auth/session", s.handleAuthSession)
		r.With(s.limitByIP("auth", 30, time.Minute)).Post("/auth/refresh", s.handleAuthRefresh)
		r.With(s.limitByIP("auth", 30, time.Minute)).Post("/auth/logout", s.handleAuthLogout)

		// Webhooks (verified by provider signature, not by JWT)
		r.With(s.limitByIP("webhook", 600, time.Minute)).Get("/webhooks/admob/ssv", s.handleAdMobSSV)
		r.With(s.limitByIP("webhook", 600, time.Minute)).Post("/webhooks/stripe", s.handleStripeWebhook)

		// Authenticated endpoints
		r.Group(func(r chi.Router) {
			r.Use(s.requireAuth)

			r.Get("/me", s.handleMe)

			r.Get("/workouts", s.handleListWorkouts)
			r.Get("/workouts/{id}", s.handleGetWorkout)

			r.With(s.limitByIP("session_write", 60, time.Minute)).Post("/sessions", s.handleCreateSession)
			r.Get("/sessions", s.handleListSessions)
			r.Get("/sessions/{id}", s.handleGetSession)
			r.Get("/xp/events", s.handleListXPEvents)

			r.Get("/quests/today", s.handleQuestsToday)
			r.With(s.limitByIP("quest_write", 30, time.Minute)).Post("/quests/{id}/complete", s.handleQuestComplete)

			r.Get("/player/card", s.handlePlayerCard)

			r.Get("/ads/credits", s.handleAdCredits)
			r.With(s.limitByIP("ad_intent", 18, time.Minute)).Post("/ads/reward-intent", s.handleAdRewardIntent)
			r.With(s.limitByIP("redeem", 12, time.Minute)).Post("/premium/redeem", s.handlePremiumRedeem)

			r.Get("/subscription", s.handleSubscription)
			r.With(s.limitByIP("billing", 12, time.Minute)).Post("/billing/checkout-session", s.handleCheckoutSession)
			r.With(s.limitByIP("billing", 12, time.Minute)).Post("/billing/portal-session", s.handlePortalSession)

			r.Get("/onboarding", s.handleGetOnboarding)
			r.Put("/onboarding", s.handlePutOnboarding)
			r.Get("/plan", s.handleGetPlan)
			r.Post("/plan/generate", s.handleGeneratePlan)
		})
	})
	return r
}

// ---------------------------------------------------------------------------
// Middleware
// ---------------------------------------------------------------------------

func (s *Server) recoverer(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rec := recover(); rec != nil {
				s.Log.Error("panic recovered", "path", r.URL.Path, "panic", rec)
				writeError(w, r, http.StatusInternalServerError, "internal_error", "Something went wrong.", nil)
			}
		}()
		next.ServeHTTP(w, r)
	})
}

func (s *Server) accessLog(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		ww := middleware.NewWrapResponseWriter(w, r.ProtoMajor)
		next.ServeHTTP(ww, r)
		s.Log.Info("request",
			"request_id", middleware.GetReqID(r.Context()),
			"method", r.Method,
			"path", r.URL.Path,
			"status", ww.Status(),
			"duration_ms", time.Since(start).Milliseconds(),
		)
	})
}

func (s *Server) cors(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		origin := r.Header.Get("Origin")
		if origin != "" {
			allowed := false
			for _, o := range s.Cfg.AllowedOrigins {
				if o == "*" || o == origin {
					allowed = true
					break
				}
			}
			if allowed {
				w.Header().Set("Access-Control-Allow-Origin", origin)
				w.Header().Set("Vary", "Origin")
				w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type")
				w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, OPTIONS")
			}
		}
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) globalRateLimit(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ip := clientIP(r)
		if !s.Limiter.allow("global:"+ip, 300, time.Minute) {
			w.Header().Set("Retry-After", "60")
			writeError(w, r, http.StatusTooManyRequests, "rate_limited", "Too many requests. Try again soon.", nil)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) limitByIP(class string, limit int, window time.Duration) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ip := clientIP(r)
			key := class + ":" + ip
			if middleware.GetReqID(r.Context()) != "" {
				if c, ok := auth.ClaimsFrom(r.Context()); ok {
					key += ":" + c.Subject
				}
			}
			if !s.Limiter.allow(key, limit, window) {
				w.Header().Set("Retry-After", "60")
				writeError(w, r, http.StatusTooManyRequests, "rate_limited", "Too many requests. Try again soon.", nil)
				return
			}
			next.ServeHTTP(w, r)
		})
	}
}

func (s *Server) requireAuth(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw := bearerToken(r)
		if raw == "" {
			writeError(w, r, http.StatusUnauthorized, "unauthenticated", "Sign in to continue.", nil)
			return
		}
		claims, err := auth.ParseAccessToken(s.Cfg.JWTSecret, s.Cfg.JWTIssuer, s.Cfg.JWTAudience, raw)
		if err != nil {
			writeError(w, r, http.StatusUnauthorized, "unauthenticated", "Session expired. Sign in again.", nil)
			return
		}
		next.ServeHTTP(w, r.WithContext(auth.WithClaims(r.Context(), claims)))
	})
}

func bearerToken(r *http.Request) string {
	h := r.Header.Get("Authorization")
	if len(h) > 7 && strings.EqualFold(h[:7], "Bearer ") {
		return strings.TrimSpace(h[7:])
	}
	return ""
}

func clientIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

// monetizationOff writes 403 monetization_disabled and returns true while the
// testing-phase flag is off (docs/backend-architecture.md 2.3.1).
func (s *Server) monetizationOff(w http.ResponseWriter, r *http.Request) bool {
	if config.MonetizationEnabled {
		return false
	}
	writeError(w, r, http.StatusForbidden, "monetization_disabled",
		"Ads and subscriptions are turned off in this testing build.", nil)
	return true
}

// ---------------------------------------------------------------------------
// JSON helpers
// ---------------------------------------------------------------------------

type errorEnvelope struct {
	Error errorDetail `json:"error"`
}

type errorDetail struct {
	Code      string            `json:"code"`
	Message   string            `json:"message"`
	RequestID string            `json:"request_id,omitempty"`
	Fields    map[string]string `json:"fields,omitempty"`
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	if v != nil {
		_ = json.NewEncoder(w).Encode(v)
	}
}

func writeError(w http.ResponseWriter, r *http.Request, status int, code, message string, fields map[string]string) {
	writeJSON(w, status, errorEnvelope{Error: errorDetail{
		Code:      code,
		Message:   message,
		RequestID: middleware.GetReqID(r.Context()),
		Fields:    fields,
	}})
}

// decodeJSON reads a JSON body (max 64 KB).
func decodeJSON(r *http.Request, dst any) error {
	body := io.LimitReader(r.Body, 64<<10)
	dec := json.NewDecoder(body)
	if err := dec.Decode(dst); err != nil {
		if errors.Is(err, io.EOF) {
			return errors.New("empty body")
		}
		return err
	}
	return nil
}

func validUUID(s string) bool {
	if len(s) != 36 {
		return false
	}
	for i, c := range s {
		switch i {
		case 8, 13, 18, 23:
			if c != '-' {
				return false
			}
		default:
			if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
				return false
			}
		}
	}
	return true
}

func randomID(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return "req"
	}
	return hex.EncodeToString(b)
}

// ---------------------------------------------------------------------------
// Simple in-memory fixed-window rate limiter (per instance)
// ---------------------------------------------------------------------------

type limitEntry struct {
	windowStart time.Time
	count       int
}

type ipLimiter struct {
	mu      sync.Mutex
	entries map[string]*limitEntry
}

func newIPLimiter() *ipLimiter {
	return &ipLimiter{entries: make(map[string]*limitEntry)}
}

func (l *ipLimiter) allow(key string, limit int, window time.Duration) bool {
	if limit <= 0 {
		return true
	}
	now := time.Now()
	l.mu.Lock()
	defer l.mu.Unlock()
	if len(l.entries) > 10000 {
		for k, e := range l.entries {
			if now.Sub(e.windowStart) > window {
				delete(l.entries, k)
			}
		}
	}
	e, ok := l.entries[key]
	if !ok || now.Sub(e.windowStart) >= window {
		l.entries[key] = &limitEntry{windowStart: now, count: 1}
		return true
	}
	if e.count >= limit {
		return false
	}
	e.count++
	return true
}

// ---------------------------------------------------------------------------
// Health
// ---------------------------------------------------------------------------

func (s *Server) handleHealthz(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

func (s *Server) handleReadyz(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()
	if err := s.DB.Ping(ctx); err != nil {
		writeError(w, r, http.StatusServiceUnavailable, "dependency_unavailable", "Database is not reachable.", nil)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ready"})
}
