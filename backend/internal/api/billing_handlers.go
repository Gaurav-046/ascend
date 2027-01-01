package api

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"ascend/backend/internal/auth"
)

// ---------------------------------------------------------------------------
// Stripe REST client (stdlib only, no SDK)
// ---------------------------------------------------------------------------

type stripeClient struct {
	SecretKey string
	HTTP      *http.Client
}

func (c *stripeClient) configured() bool { return c.SecretKey != "" }

func (c *stripeClient) do(ctx context.Context, method, path string, form url.Values) (map[string]any, int, error) {
	var body io.Reader
	if form != nil {
		body = strings.NewReader(form.Encode())
	}
	req, err := http.NewRequestWithContext(ctx, method, "https://api.stripe.com/v1"+path, body)
	if err != nil {
		return nil, 0, err
	}
	req.Header.Set("Authorization", "Bearer "+c.SecretKey)
	if form != nil {
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return nil, 0, err
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, 2<<20))
	out := map[string]any{}
	_ = json.Unmarshal(raw, &out)
	return out, resp.StatusCode, nil
}

func (c *stripeClient) post(ctx context.Context, path string, form url.Values) (map[string]any, int, error) {
	return c.do(ctx, http.MethodPost, path, form)
}

func (c *stripeClient) get(ctx context.Context, path string) (map[string]any, int, error) {
	return c.do(ctx, http.MethodGet, path, nil)
}

// ---------------------------------------------------------------------------
// GET /v1/subscription — live plan status and unified premium state.
// ---------------------------------------------------------------------------

func maskID(id string) string {
	if len(id) <= 8 {
		return "••••"
	}
	return id[:4] + "••••" + id[len(id)-4:]
}

// GET /v1/subscription
func (s *Server) handleSubscription(w http.ResponseWriter, r *http.Request) {
	if s.monetizationOff(w, r) {
		return
	}
	claims, _ := auth.ClaimsFrom(r.Context())
	uid := claims.Subject
	ctx := r.Context()

	var sub map[string]any
	var (
		status, providerSubID string
		planInterval          *string
		periodEnd             *time.Time
		cancelAtEnd           bool
	)
	err := s.DB.QueryRow(ctx,
		`select status::text, plan_interval, current_period_end, cancel_at_period_end, provider_sub_id
		 from public.subscriptions
		 where user_id = $1
		 order by updated_at desc
		 limit 1`, uid,
	).Scan(&status, &planInterval, &periodEnd, &cancelAtEnd, &providerSubID)
	if err == nil {
		if periodEnd != nil {
			t := periodEnd.UTC()
			periodEnd = &t
		}
		sub = map[string]any{
			"status": status, "plan_interval": planInterval, "current_period_end": periodEnd,
			"cancel_at_period_end": cancelAtEnd, "provider_sub_id": maskID(providerSubID),
		}
	} else if !errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the subscription.", nil)
		return
	}

	active, until, source, err := s.premiumSummary(ctx, uid)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load premium state.", nil)
		return
	}
	var credits int
	var adUntil *time.Time
	err = s.DB.QueryRow(ctx,
		`select credits, premium_until from public.premium_balance where user_id = $1`, uid,
	).Scan(&credits, &adUntil)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load credits.", nil)
		return
	}
	if adUntil != nil {
		t := adUntil.UTC()
		adUntil = &t
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"subscription": sub,
		"premium": map[string]any{
			"active": active, "until": until, "source": source,
			"is_premium": active, "entitlement_expires_at": until,
		},
		"credits": map[string]any{"credits": credits, "premium_until": adUntil},
	})
}

// POST /v1/billing/checkout-session
func (s *Server) handleCheckoutSession(w http.ResponseWriter, r *http.Request) {
	if s.monetizationOff(w, r) {
		return
	}
	claims, _ := auth.ClaimsFrom(r.Context())
	uid := claims.Subject
	var req struct {
		Plan string `json:"plan"`
	}
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, r, http.StatusBadRequest, "bad_json", "Request body is not valid JSON.", nil)
		return
	}
	var price string
	switch req.Plan {
	case "month":
		price = s.Cfg.StripePriceMonth
	case "quarter":
		price = getenvDefault("STRIPE_PRICE_QUARTER", "")
	case "year":
		price = s.Cfg.StripePriceYear
	default:
		writeError(w, r, http.StatusUnprocessableEntity, "validation_failed", "Plan must be month, quarter or year.",
			map[string]string{"plan": "must be month, quarter or year"})
		return
	}
	if !s.Stripe.configured() || price == "" {
		writeError(w, r, http.StatusServiceUnavailable, "billing_not_configured",
			"Billing is not set up on the server yet.", nil)
		return
	}
	var customerID *string
	_ = s.DB.QueryRow(r.Context(),
		`select provider_customer_id from public.subscriptions
		 where user_id = $1 and provider_customer_id is not null
		 order by updated_at desc limit 1`, uid).Scan(&customerID)

	form := url.Values{}
	form.Set("mode", "subscription")
	form.Set("client_reference_id", uid)
	form.Set("success_url", s.Cfg.StripeSuccessURL)
	form.Set("cancel_url", s.Cfg.StripeCancelURL)
	form.Set("line_items[0][price]", price)
	form.Set("line_items[0][quantity]", "1")
	form.Set("subscription_data[metadata][user_id]", uid)
	form.Set("metadata[user_id]", uid)
	if customerID != nil && *customerID != "" {
		form.Set("customer", *customerID)
	}
	session, status, err := s.Stripe.post(r.Context(), "/checkout/sessions", form)
	if err != nil || status >= 400 {
		s.Log.Error("stripe checkout failed", "status", status)
		writeError(w, r, http.StatusBadGateway, "billing_unavailable", "Could not start checkout. Try again.", nil)
		return
	}
	u, _ := session["url"].(string)
	if u == "" {
		writeError(w, r, http.StatusBadGateway, "billing_unavailable", "Stripe did not return a checkout link.", nil)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"url": u, "expires_at": session["expires_at"]})
}

// POST /v1/billing/portal-session
func (s *Server) handlePortalSession(w http.ResponseWriter, r *http.Request) {
	if s.monetizationOff(w, r) {
		return
	}
	claims, _ := auth.ClaimsFrom(r.Context())
	uid := claims.Subject
	var customerID *string
	err := s.DB.QueryRow(r.Context(),
		`select provider_customer_id from public.subscriptions
		 where user_id = $1 and provider_customer_id is not null
		 order by updated_at desc limit 1`, uid).Scan(&customerID)
	if errors.Is(err, pgx.ErrNoRows) || customerID == nil || *customerID == "" {
		writeError(w, r, http.StatusConflict, "not_eligible", "There is no billing account to manage yet.", nil)
		return
	}
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the billing account.", nil)
		return
	}
	if !s.Stripe.configured() {
		writeError(w, r, http.StatusServiceUnavailable, "billing_not_configured",
			"Billing is not set up on the server yet.", nil)
		return
	}
	form := url.Values{}
	form.Set("customer", *customerID)
	form.Set("return_url", s.Cfg.StripePortalReturn)
	session, status, err := s.Stripe.post(r.Context(), "/billing_portal/sessions", form)
	if err != nil || status >= 400 {
		writeError(w, r, http.StatusBadGateway, "billing_unavailable", "Could not open the billing portal. Try again.", nil)
		return
	}
	u, _ := session["url"].(string)
	if u == "" {
		writeError(w, r, http.StatusBadGateway, "billing_unavailable", "Stripe did not return a portal link.", nil)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"url": u})
}
