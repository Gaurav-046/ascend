package api

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"ascend/backend/internal/auth"
	"ascend/backend/internal/config"
)

// creditsToPremium is the number of ad credits that buy +7 premium days.
const creditsToPremium = 8

// premiumDaysPerRedemption is the premium time added per redemption.
const premiumDaysPerRedemption = 7

// ---------------------------------------------------------------------------
// Claim intent token: v1.<base64url(payload)>.<base64url(hmac)>
// payload = {"u":"<user uuid>","n":"<nonce uuid>","t":<unix seconds>}
// ---------------------------------------------------------------------------

type claimIntent struct {
	User  string `json:"u"`
	Nonce string `json:"n"`
	Time  int64  `json:"t"`
}

func (s *Server) signClaimIntent(in claimIntent) (string, error) {
	payload, err := json.Marshal(in)
	if err != nil {
		return "", err
	}
	enc := base64.RawURLEncoding.EncodeToString(payload)
	mac := hmac.New(sha256.New, s.Cfg.IntentHMACKey)
	mac.Write([]byte(enc))
	sig := base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
	return "v1." + enc + "." + sig, nil
}

// verifyClaimIntent checks the token format, HMAC and the maximum age.
func (s *Server) verifyClaimIntent(token string, now time.Time) (*claimIntent, error) {
	parts := strings.Split(token, ".")
	if len(parts) != 3 || parts[0] != "v1" {
		return nil, errors.New("bad token format")
	}
	mac := hmac.New(sha256.New, s.Cfg.IntentHMACKey)
	mac.Write([]byte(parts[1]))
	expected := mac.Sum(nil)
	got, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil || !hmac.Equal(expected, got) {
		return nil, errors.New("bad token signature")
	}
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return nil, err
	}
	var in claimIntent
	if err := json.Unmarshal(payload, &in); err != nil {
		return nil, err
	}
	if !validUUID(in.User) || !validUUID(in.Nonce) {
		return nil, errors.New("bad token payload")
	}
	issued := time.Unix(in.Time, 0).UTC()
	if issued.After(now.Add(time.Minute)) || now.Sub(issued) > s.Cfg.AdMaxIntentAge {
		return nil, errors.New("token expired")
	}
	return &in, nil
}

// ensureBalance creates the premium_balance row if it is missing.
func (s *Server) ensureBalance(ctx context.Context, uid string) error {
	_, err := s.DB.Exec(ctx,
		`insert into public.premium_balance (user_id) values ($1) on conflict (user_id) do nothing`, uid)
	return err
}

// GET /v1/ads/credits
func (s *Server) handleAdCredits(w http.ResponseWriter, r *http.Request) {
	if s.monetizationOff(w, r) {
		return
	}
	claims, _ := auth.ClaimsFrom(r.Context())
	uid := claims.Subject
	ctx := r.Context()
	if err := s.ensureBalance(ctx, uid); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load credits.", nil)
		return
	}
	var credits, lifetimeCredits, lifetimeRedeemed int
	var premiumUntil *time.Time
	if err := s.DB.QueryRow(ctx,
		`select credits, lifetime_credits, lifetime_redeemed, premium_until
		 from public.premium_balance where user_id = $1`, uid,
	).Scan(&credits, &lifetimeCredits, &lifetimeRedeemed, &premiumUntil); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load credits.", nil)
		return
	}
	if premiumUntil != nil {
		t := premiumUntil.UTC()
		premiumUntil = &t
	}
	date := localDate(time.Now().UTC(), userLocation(s.userTimezone(ctx, uid)))
	used, err := s.creditedAdsToday(ctx, uid, date)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load ad usage.", nil)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"credits": credits, "lifetime_credits": lifetimeCredits, "lifetime_redeemed": lifetimeRedeemed,
		"credits_to_premium": creditsToPremium, "premium_until": premiumUntil,
		"daily_ad_credits_used": used, "daily_ad_credit_cap": s.Cfg.AdDailyCap,
	})
}

// POST /v1/ads/reward-intent — opt-in claim token for one rewarded ad.
func (s *Server) handleAdRewardIntent(w http.ResponseWriter, r *http.Request) {
	if s.monetizationOff(w, r) {
		return
	}
	claims, _ := auth.ClaimsFrom(r.Context())
	uid := claims.Subject
	ctx := r.Context()
	if err := s.ensureBalance(ctx, uid); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not create a claim token.", nil)
		return
	}
	var credits int
	if err := s.DB.QueryRow(ctx, `select credits from public.premium_balance where user_id = $1`, uid).Scan(&credits); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not create a claim token.", nil)
		return
	}
	date := localDate(time.Now().UTC(), userLocation(s.userTimezone(ctx, uid)))
	used, err := s.creditedAdsToday(ctx, uid, date)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not create a claim token.", nil)
		return
	}
	nonce := randomID(16) // formatted as UUID below
	nonceUUID := nonce[:8] + "-" + nonce[8:12] + "-4" + nonce[13:16] + "-8" + nonce[17:20] + "-" + nonce[20:32]
	token, err := s.signClaimIntent(claimIntent{User: uid, Nonce: nonceUUID, Time: time.Now().UTC().Unix()})
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not sign the claim token.", nil)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"claim_token": token, "expires_in": int(s.Cfg.IntentTTL.Seconds()),
		"ad_unit": s.Cfg.AdUnit, "min_watch_seconds": s.Cfg.AdMinWatchSeconds,
		"eligible": used < s.Cfg.AdDailyCap, "credits": credits,
		"daily_ad_credits_used": used, "daily_ad_credit_cap": s.Cfg.AdDailyCap,
	})
}

// POST /v1/premium/redeem — 8 credits become +7 days, stacked on existing time.
// The SQL function redeem_premium_credits() relies on auth.uid(), which only
// exists through PostgREST; the API therefore performs the same locked
// transaction directly as the backend role.
func (s *Server) handlePremiumRedeem(w http.ResponseWriter, r *http.Request) {
	if s.monetizationOff(w, r) {
		return
	}
	claims, _ := auth.ClaimsFrom(r.Context())
	uid := claims.Subject
	ctx := r.Context()

	tx, err := s.DB.Begin(ctx)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not start the transaction.", nil)
		return
	}
	defer func() { _ = tx.Rollback(ctx) }()

	if _, err := tx.Exec(ctx,
		`insert into public.premium_balance (user_id) values ($1) on conflict (user_id) do nothing`, uid); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not redeem credits.", nil)
		return
	}
	var credits int
	var until *time.Time
	if err := tx.QueryRow(ctx,
		`select credits, premium_until from public.premium_balance where user_id = $1 for update`, uid,
	).Scan(&credits, &until); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not redeem credits.", nil)
		return
	}
	if credits < creditsToPremium {
		writeError(w, r, http.StatusConflict, "not_enough_credits",
			"You need more ad credits to redeem premium time.", nil)
		return
	}
	now := time.Now().UTC()
	base := now
	if until != nil && until.After(now) {
		base = until.UTC()
	}
	newUntil := base.Add(premiumDaysPerRedemption * 24 * time.Hour)
	newCredits := credits - creditsToPremium
	if _, err := tx.Exec(ctx,
		`update public.premium_balance
		 set credits = $2, lifetime_redeemed = lifetime_redeemed + $3, premium_until = $4
		 where user_id = $1`, uid, newCredits, creditsToPremium, newUntil); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not redeem credits.", nil)
		return
	}
	if err := tx.Commit(ctx); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not redeem credits.", nil)
		return
	}

	// Fresh access token so the signed premium claim matches the database.
	user, err := s.loadUser(ctx, uid)
	if err == nil {
		if access, err := s.mintToken(user, claims.Sid); err == nil {
			writeJSON(w, http.StatusOK, map[string]any{
				"credits": newCredits, "premium_until": newUntil,
				"access_token": access, "expires_in": int(s.Cfg.AccessTTL.Seconds()),
			})
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"credits": newCredits, "premium_until": newUntil,
	})
}

// premiumUntilForUser returns the stored ad-credit premium end time.
func (s *Server) adPremiumUntil(ctx context.Context, uid string) (*time.Time, error) {
	var until *time.Time
	err := s.DB.QueryRow(ctx,
		`select premium_until from public.premium_balance where user_id = $1`, uid).Scan(&until)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if until != nil {
		t := until.UTC()
		until = &t
	}
	return until, nil
}

// compile-time use of config so the import stays when flags move.
var _ = config.MonetizationEnabled
