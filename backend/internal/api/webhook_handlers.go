package api

import (
	"context"
	"crypto/ecdsa"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"

	"ascend/backend/internal/config"
)

// ---------------------------------------------------------------------------
// AdMob SSV verifier
// ---------------------------------------------------------------------------

const admobKeysURL = "https://www.gstatic.com/admob/reward/verifier-keys.json"

type admobVerifier struct {
	HTTP    *http.Client
	mu      sync.Mutex
	keys    map[string]*ecdsa.PublicKey
	fetched time.Time
}

func newAdMobVerifier(hc *http.Client) *admobVerifier {
	return &admobVerifier{HTTP: hc, keys: map[string]*ecdsa.PublicKey{}}
}

type admobKeyDoc struct {
	Keys []struct {
		KeyID string `json:"keyId"`
		PEM   string `json:"pem"`
	} `json:"keys"`
}

func (v *admobVerifier) key(ctx context.Context, kid string) (*ecdsa.PublicKey, error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	if k, ok := v.keys[kid]; ok && time.Since(v.fetched) < 12*time.Hour {
		return k, nil
	}
	if time.Since(v.fetched) < time.Minute && len(v.keys) > 0 {
		return v.keys[kid], nil // key not found and refreshed recently
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, admobKeysURL, nil)
	if err != nil {
		return nil, err
	}
	resp, err := v.HTTP.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	var doc admobKeyDoc
	if err := json.Unmarshal(raw, &doc); err != nil {
		return nil, err
	}
	fresh := map[string]*ecdsa.PublicKey{}
	for _, k := range doc.Keys {
		block, _ := pem.Decode([]byte(k.PEM))
		if block == nil {
			continue
		}
		pub, err := x509.ParsePKIXPublicKey(block.Bytes)
		if err != nil {
			continue
		}
		if ec, ok := pub.(*ecdsa.PublicKey); ok {
			fresh[k.KeyID] = ec
		}
	}
	v.keys = fresh
	v.fetched = time.Now()
	k, ok := v.keys[kid]
	if !ok {
		return nil, errors.New("unknown admob key id")
	}
	return k, nil
}

// GET /v1/webhooks/admob/ssv — Google AdMob server-to-server callback.
func (s *Server) handleAdMobSSV(w http.ResponseWriter, r *http.Request) {
	if !config.MonetizationEnabled {
		writeError(w, r, http.StatusForbidden, "monetization_disabled", "Ads are turned off in this testing build.", nil)
		return
	}
	ctx := r.Context()
	raw := r.URL.RawQuery
	if len(raw) == 0 || len(raw) > 8192 {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	idx := strings.Index(raw, "&signature=")
	if idx <= 0 {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	signed := raw[:idx]
	q, err := url.ParseQuery(raw)
	if err != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	txnID := q.Get("transaction_id")
	customData := q.Get("custom_data")
	keyID := q.Get("key_id")
	sigRaw := q.Get("signature")
	if txnID == "" || customData == "" || keyID == "" || sigRaw == "" || len(txnID) > 128 || len(customData) > 256 {
		w.WriteHeader(http.StatusBadRequest)
		return
	}

	pub, err := s.AdMob.key(ctx, keyID)
	if err != nil {
		writeError(w, r, http.StatusServiceUnavailable, "dependency_unavailable", "Verifier keys are not reachable.", nil)
		return
	}
	sig, err := base64.RawURLEncoding.DecodeString(sigRaw)
	if err != nil {
		sig, err = base64.URLEncoding.DecodeString(sigRaw)
	}
	sum := sha256.Sum256([]byte(signed))
	if err != nil || !ecdsa.VerifyASN1(pub, sum[:], sig) {
		s.Log.Warn("ads.ssv_bad_signature", "transaction_id", txnID)
		w.WriteHeader(http.StatusForbidden)
		return
	}

	now := time.Now().UTC()
	intent, err := s.verifyClaimIntent(customData, now)
	if err != nil {
		s.Log.Warn("ads.ssv_bad_intent", "transaction_id", txnID)
		writeJSON(w, http.StatusOK, map[string]string{"status": "rejected"})
		return
	}
	tsMs, err := strconv.ParseInt(q.Get("timestamp"), 10, 64)
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]string{"status": "rejected"})
		return
	}
	intentMs := intent.Time * 1000
	if tsMs-intentMs < int64(s.Cfg.AdMinWatchSeconds)*1000 {
		writeJSON(w, http.StatusOK, map[string]string{"status": "rejected"})
		return
	}

	// Velocity B: gap since the previous credited view.
	var lastCredited *time.Time
	if err := s.DB.QueryRow(ctx,
		`select max(credited_at) from public.ad_reward_events
		 where user_id = $1 and status = 'credited'`, intent.User,
	).Scan(&lastCredited); err != nil && !errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusServiceUnavailable, "dependency_unavailable", "Database is not reachable.", nil)
		return
	}
	if lastCredited != nil && now.Sub(*lastCredited) < s.Cfg.VelocityMinGap {
		writeJSON(w, http.StatusOK, map[string]string{"status": "rejected"})
		return
	}
	// Velocity C: too many credited views in the last 10 minutes.
	var recent int
	if err := s.DB.QueryRow(ctx,
		`select count(*) from public.ad_reward_events
		 where user_id = $1 and status = 'credited' and created_at > $2`,
		intent.User, now.Add(-10*time.Minute),
	).Scan(&recent); err != nil {
		writeError(w, r, http.StatusServiceUnavailable, "dependency_unavailable", "Database is not reachable.", nil)
		return
	}
	if recent >= s.Cfg.VelocityMaxPer10 {
		writeJSON(w, http.StatusOK, map[string]string{"status": "rejected"})
		return
	}

	// User must still exist.
	var exists bool
	if err := s.DB.QueryRow(ctx, `select exists(select 1 from public.users where id = $1)`, intent.User).Scan(&exists); err != nil {
		writeError(w, r, http.StatusServiceUnavailable, "dependency_unavailable", "Database is not reachable.", nil)
		return
	}
	if !exists {
		writeJSON(w, http.StatusOK, map[string]string{"status": "rejected"})
		return
	}

	date := localDate(now, userLocation(s.userTimezone(ctx, intent.User)))
	audit, _ := json.Marshal(map[string]any{
		"reward_item": q.Get("reward_item"), "reward_amount": q.Get("reward_amount"),
		"ssv_timestamp": tsMs, "intent_age_ms": tsMs - intentMs, "flags": []string{},
	})
	var resultRaw []byte
	if err := s.DB.QueryRow(ctx,
		`select public.record_verified_ad_reward($1::uuid, 'admob', $2, $3, $4::date, $5::jsonb, $6::uuid)`,
		intent.User, txnID, q.Get("ad_unit"), date, string(audit), intent.Nonce,
	).Scan(&resultRaw); err != nil {
		s.Log.Error("admob credit failed", "error", err.Error())
		writeError(w, r, http.StatusServiceUnavailable, "dependency_unavailable", "Could not record the reward.", nil)
		return
	}
	var result struct {
		Status    string `json:"status"`
		Duplicate bool   `json:"duplicate"`
	}
	_ = json.Unmarshal(resultRaw, &result)
	status := "capped"
	if result.Duplicate {
		status = "duplicate"
	} else if result.Status == "credited" {
		status = "credited"
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": status})
}

// ---------------------------------------------------------------------------
// Stripe webhook
// ---------------------------------------------------------------------------

// verifyStripeSignature checks the Stripe-Signature header (t=..., v1=...).
func verifyStripeSignature(secret string, header string, body []byte, now time.Time) bool {
	if secret == "" || header == "" {
		return false
	}
	var ts int64
	var sigs []string
	for _, part := range strings.Split(header, ",") {
		kv := strings.SplitN(strings.TrimSpace(part), "=", 2)
		if len(kv) != 2 {
			continue
		}
		switch kv[0] {
		case "t":
			ts, _ = strconv.ParseInt(kv[1], 10, 64)
		case "v1":
			sigs = append(sigs, kv[1])
		}
	}
	if ts == 0 || len(sigs) == 0 {
		return false
	}
	if diff := now.Unix() - ts; diff > 300 || diff < -300 {
		return false
	}
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(strconv.FormatInt(ts, 10)))
	mac.Write([]byte("."))
	mac.Write(body)
	expected := hex.EncodeToString(mac.Sum(nil))
	for _, sig := range sigs {
		if hmac.Equal([]byte(sig), []byte(expected)) {
			return true
		}
	}
	return false
}

// POST /v1/webhooks/stripe
func (s *Server) handleStripeWebhook(w http.ResponseWriter, r *http.Request) {
	if !config.MonetizationEnabled {
		writeError(w, r, http.StatusForbidden, "monetization_disabled", "Billing is turned off in this testing build.", nil)
		return
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, 512<<10))
	if err != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	if !verifyStripeSignature(s.Cfg.StripeWebhookSecret, r.Header.Get("Stripe-Signature"), body, time.Now().UTC()) {
		s.Log.Warn("billing.webhook_bad_signature")
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	var event struct {
		ID      string `json:"id"`
		Type    string `json:"type"`
		Created int64  `json:"created"`
		Data    struct {
			Object map[string]any `json:"object"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &event); err != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	obj := event.Data.Object
	ctx := r.Context()
	eventTime := time.Unix(event.Created, 0).UTC()

	userID := ""
	subID := ""

	switch event.Type {
	case "checkout.session.completed":
		if mode, _ := obj["mode"].(string); mode != "" && mode != "subscription" {
			break
		}
		userID = strOf(obj["client_reference_id"])
		subID = strOf(obj["subscription"])
	case "customer.subscription.created", "customer.subscription.updated",
		"customer.subscription.deleted", "customer.subscription.paused",
		"customer.subscription.resumed":
		subID = strOf(obj["id"])
		if md, ok := obj["metadata"].(map[string]any); ok {
			userID = strOf(md["user_id"])
		}
	case "invoice.paid", "invoice.payment_failed":
		subID = strOf(obj["subscription"])
		if subID == "" {
			if parent, ok := obj["parent"].(map[string]any); ok {
				if sd, ok := parent["subscription_details"].(map[string]any); ok {
					subID = strOf(sd["subscription"])
				}
			}
		}
	}
	if subID != "" && userID == "" {
		var existing string
		if err := s.DB.QueryRow(ctx,
			`select user_id::text from public.subscriptions where provider_sub_id = $1`, subID,
		).Scan(&existing); err == nil {
			userID = existing
		}
	}
	if userID != "" && validUUID(userID) && subID != "" {
		if err := s.syncStripeSubscription(ctx, userID, subID, event.ID, eventTime); err != nil {
			s.Log.Error("billing.webhook_sync_failed", "event_id", event.ID, "error", err.Error())
			// Let Stripe retry: the sync is idempotent.
			writeError(w, r, http.StatusServiceUnavailable, "dependency_unavailable", "Could not sync the subscription.", nil)
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"received": true})
}

// syncStripeSubscription fetches the full subscription from Stripe and stores
// it through sync_stripe_subscription().
func (s *Server) syncStripeSubscription(ctx context.Context, userID, subID, eventID string, eventTime time.Time) error {
	if !s.Stripe.configured() {
		return errors.New("stripe is not configured")
	}
	sub, status, err := s.Stripe.get(ctx, "/subscriptions/"+url.PathEscape(subID))
	if err != nil {
		return err
	}
	if status == http.StatusNotFound {
		sub = map[string]any{"id": subID, "status": "canceled"}
	} else if status >= 400 {
		return errors.New("stripe subscription fetch failed")
	}
	subStatus := normalizeStripeStatus(strOf(sub["status"]))
	customer := strOf(sub["customer"])

	var priceID string
	var interval *string
	if items, ok := sub["items"].(map[string]any); ok {
		if data, ok := items["data"].([]any); ok && len(data) > 0 {
			if item, ok := data[0].(map[string]any); ok {
				if price, ok := item["price"].(map[string]any); ok {
					priceID = strOf(price["id"])
					if rec, ok := price["recurring"].(map[string]any); ok {
						if iv := strOf(rec["interval"]); iv == "month" || iv == "year" {
							interval = &iv
						}
					}
				}
				if interval == nil {
					// Old API style: item.plan exists on the item.
					if plan, ok := item["plan"].(map[string]any); ok && priceID == "" {
						priceID = strOf(plan["id"])
					}
				}
			}
		}
	}
	periodStart := unixTime(sub["current_period_start"])
	periodEnd := unixTime(sub["current_period_end"])
	if periodEnd == nil {
		if items, ok := sub["items"].(map[string]any); ok {
			if data, ok := items["data"].([]any); ok && len(data) > 0 {
				if item, ok := data[0].(map[string]any); ok {
					if periodStart == nil {
						periodStart = unixTime(item["current_period_start"])
					}
					periodEnd = unixTime(item["current_period_end"])
				}
			}
		}
	}
	var periodStartArg, periodEndArg any
	if periodStart != nil {
		periodStartArg = *periodStart
	}
	if periodEnd != nil {
		periodEndArg = *periodEnd
	}
	cancelAtEnd, _ := sub["cancel_at_period_end"].(bool)
	canceledAt := unixTime(sub["canceled_at"])
	var canceledArg any
	if canceledAt != nil {
		canceledArg = *canceledAt
	}
	var customerArg, priceArg, intervalArg any
	if customer != "" {
		customerArg = customer
	}
	if priceID != "" {
		priceArg = priceID
	}
	if interval != nil {
		intervalArg = *interval
	}

	var result []byte
	err = s.DB.QueryRow(ctx,
		`select public.sync_stripe_subscription(
		   $1::uuid, $2, $3::public.subscription_status, $4, $5, $6,
		   $7::timestamptz, $8::timestamptz, $9, $10::timestamptz, $11, $12::timestamptz)`,
		userID, subID, subStatus, customerArg, priceArg, intervalArg,
		periodStartArg, periodEndArg, cancelAtEnd, canceledArg, eventID, eventTime,
	).Scan(&result)
	if err != nil {
		return err
	}
	s.Log.Info("billing.webhook_applied", "event_id", eventID, "user_id", userID, "status", subStatus)
	return nil
}

func normalizeStripeStatus(s string) string {
	switch s {
	case "active", "trialing", "past_due", "canceled", "unpaid", "incomplete", "incomplete_expired", "paused":
		return s
	}
	return "incomplete"
}

func strOf(v any) string {
	s, _ := v.(string)
	return s
}

func unixTime(v any) *time.Time {
	f, ok := v.(float64)
	if !ok || f <= 0 {
		return nil
	}
	t := time.Unix(int64(f), 0).UTC()
	return &t
}
