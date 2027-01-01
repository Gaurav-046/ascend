package api

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"ascend/backend/internal/auth"
	"ascend/backend/internal/config"
)

// userJSON is the profile object returned by /v1/auth/* and /v1/me.
type userJSON struct {
	ID           string     `json:"id"`
	Username     *string    `json:"username"`
	DisplayName  string     `json:"display_name"`
	Timezone     string     `json:"timezone"`
	Level        int        `json:"level"`
	Rank         string     `json:"rank"`
	Premium      bool       `json:"premium"`
	PremiumUntil *time.Time `json:"premium_until"`
}

type authEnvelope struct {
	AccessToken      string    `json:"access_token"`
	RefreshToken     string    `json:"refresh_token"`
	TokenType        string    `json:"token_type"`
	ExpiresIn        int       `json:"expires_in"`
	RefreshExpiresIn int       `json:"refresh_expires_in"`
	User             *userJSON `json:"user,omitempty"`
}

// premiumAccessUntilSQL returns the effective premium end time, or NULL when
// the user has no premium (premium_access_until returns -infinity then).
const premiumAccessUntilSQL = `
select nullif(greatest(
  coalesce((select pb.premium_until from public.premium_balance pb where pb.user_id = $1), '-infinity'::timestamptz),
  coalesce((select max(s.current_period_end) from public.subscriptions s
            where s.user_id = $1 and s.status in ('active', 'trialing', 'past_due')), '-infinity'::timestamptz)
), '-infinity'::timestamptz)`

// premiumAccessUntil reads the effective premium end time from the database.
func (s *Server) premiumAccessUntil(ctx context.Context, userID string) (*time.Time, error) {
	var until *time.Time
	if err := s.DB.QueryRow(ctx, premiumAccessUntilSQL, userID).Scan(&until); err != nil {
		return nil, err
	}
	if until != nil {
		u := until.UTC()
		until = &u
	}
	return until, nil
}

// loadUser reads the profile row and premium state for one user.
func (s *Server) loadUser(ctx context.Context, userID string) (*userJSON, error) {
	u := &userJSON{}
	err := s.DB.QueryRow(ctx,
		`select id::text, username, display_name, timezone, level::int, rank::text
		 from public.users where id = $1`, userID,
	).Scan(&u.ID, &u.Username, &u.DisplayName, &u.Timezone, &u.Level, &u.Rank)
	if err != nil {
		return nil, err
	}
	until, err := s.premiumAccessUntil(ctx, userID)
	if err != nil {
		return nil, err
	}
	u.PremiumUntil = until
	// Testing phase: while monetization is off every authenticated user is
	// premium. The signed claim and /v1/me therefore report premium = true.
	u.Premium = !config.MonetizationEnabled || (until != nil && until.After(time.Now().UTC()))
	return u, nil
}

// provisionUser creates the companion rows for a new account. Existing rows
// are not touched (on conflict do nothing).
func (s *Server) provisionUser(ctx context.Context, userID, displayName string) error {
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if displayName == "" {
		displayName = "Hunter"
	}
	if _, err := tx.Exec(ctx,
		`insert into public.users (id, display_name) values ($1, $2)
		 on conflict (id) do nothing`, userID, displayName); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx,
		`insert into public.streaks (user_id) values ($1) on conflict (user_id) do nothing`, userID); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx,
		`insert into public.premium_balance (user_id) values ($1) on conflict (user_id) do nothing`, userID); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx,
		`insert into public.user_stats (user_id, stat)
		 select $1, s::public.stat_kind
		 from unnest(array['strength','endurance','agility','discipline']) as s
		 on conflict do nothing`, userID); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

type sessionRequest struct {
	SupabaseAccessToken string `json:"supabase_access_token"`
}

// POST /v1/auth/session — exchange a Supabase token for Ascend tokens.
func (s *Server) handleAuthSession(w http.ResponseWriter, r *http.Request) {
	var req sessionRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, r, http.StatusBadRequest, "bad_json", "Request body is not valid JSON.", nil)
		return
	}
	if len(req.SupabaseAccessToken) < 20 {
		writeError(w, r, http.StatusUnprocessableEntity, "validation_failed", "Request body is not valid.",
			map[string]string{"supabase_access_token": "is required"})
		return
	}
	s.issueSessionForSupabaseToken(w, r, req.SupabaseAccessToken)
}

func (s *Server) issueSessionForSupabaseToken(w http.ResponseWriter, r *http.Request, supaToken string) {
	ctx := r.Context()
	su, err := s.Supabase.VerifyToken(ctx, supaToken)
	if errors.Is(err, auth.ErrInvalidSupabaseToken) {
		writeError(w, r, http.StatusUnauthorized, "invalid_supabase_token", "Sign-in token is not valid.", nil)
		return
	}
	if err != nil {
		writeError(w, r, http.StatusServiceUnavailable, "identity_provider_unavailable", "Sign-in service is not reachable.", nil)
		return
	}
	if err := s.provisionUser(ctx, su.ID, su.DisplayName); err != nil {
		s.Log.Error("provision failed", "error", err.Error())
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not prepare the account.", nil)
		return
	}
	issued, err := s.Refresh.Issue(ctx, su.ID, s.Cfg.RefreshTTL)
	if err != nil {
		s.Log.Error("refresh issue failed", "error", err.Error())
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not create a session.", nil)
		return
	}
	user, err := s.loadUser(ctx, su.ID)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the profile.", nil)
		return
	}
	access, err := s.mintToken(user, issued.FamilyID)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not sign the session.", nil)
		return
	}
	writeJSON(w, http.StatusOK, authEnvelope{
		AccessToken:      access,
		RefreshToken:     issued.Token,
		TokenType:        "Bearer",
		ExpiresIn:        int(s.Cfg.AccessTTL.Seconds()),
		RefreshExpiresIn: int(time.Until(issued.ExpiresAt).Seconds()),
		User:             user,
	})
}

func (s *Server) mintToken(user *userJSON, familyID string) (string, error) {
	return auth.MintAccessToken(auth.MintInput{
		Secret:       s.Cfg.JWTSecret,
		Issuer:       s.Cfg.JWTIssuer,
		Audience:     s.Cfg.JWTAudience,
		TTL:          s.Cfg.AccessTTL,
		UserID:       user.ID,
		FamilyID:     familyID,
		Premium:      user.Premium,
		PremiumUntil: user.PremiumUntil,
		Level:        user.Level,
		Rank:         user.Rank,
	})
}

type credentialsRequest struct {
	Email       string `json:"email"`
	Password    string `json:"password"`
	DisplayName string `json:"display_name"`
}

// POST /v1/auth/register — optional server-side signup through Supabase Auth.
// The Flutter app normally signs up with the Supabase SDK directly.
func (s *Server) handleRegister(w http.ResponseWriter, r *http.Request) {
	var req credentialsRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, r, http.StatusBadRequest, "bad_json", "Request body is not valid JSON.", nil)
		return
	}
	if !strings.Contains(req.Email, "@") || len(req.Password) < 8 {
		writeError(w, r, http.StatusUnprocessableEntity, "validation_failed", "Request body is not valid.",
			map[string]string{"email": "must be an email", "password": "must be at least 8 characters"})
		return
	}
	status, out, err := s.Supabase.SignUp(r.Context(), req.Email, req.Password, req.DisplayName)
	if err != nil {
		writeError(w, r, http.StatusServiceUnavailable, "identity_provider_unavailable", "Sign-in service is not reachable.", nil)
		return
	}
	if status >= 400 {
		msg, _ := out["msg"].(string)
		if msg == "" {
			msg = "Sign-up failed."
		}
		writeError(w, r, http.StatusUnprocessableEntity, "signup_failed", msg, nil)
		return
	}
	if tok, _ := out["access_token"].(string); tok != "" {
		s.issueSessionForSupabaseToken(w, r, tok)
		return
	}
	// Email confirmation is required before a session exists.
	writeJSON(w, http.StatusOK, map[string]string{
		"status":  "confirmation_required",
		"message": "Check your email to confirm the account, then sign in.",
	})
}

// POST /v1/auth/login — optional server-side password login through Supabase.
func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	var req credentialsRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, r, http.StatusBadRequest, "bad_json", "Request body is not valid JSON.", nil)
		return
	}
	if req.Email == "" || req.Password == "" {
		writeError(w, r, http.StatusUnprocessableEntity, "validation_failed", "Email and password are required.", nil)
		return
	}
	status, out, err := s.Supabase.SignInWithPassword(r.Context(), req.Email, req.Password)
	if err != nil {
		writeError(w, r, http.StatusServiceUnavailable, "identity_provider_unavailable", "Sign-in service is not reachable.", nil)
		return
	}
	if status >= 400 {
		writeError(w, r, http.StatusUnauthorized, "invalid_credentials", "Email or password is not correct.", nil)
		return
	}
	tok, _ := out["access_token"].(string)
	if tok == "" {
		writeError(w, r, http.StatusUnauthorized, "invalid_credentials", "Email or password is not correct.", nil)
		return
	}
	s.issueSessionForSupabaseToken(w, r, tok)
}

type refreshRequest struct {
	RefreshToken string `json:"refresh_token"`
}

// POST /v1/auth/refresh — rotate the refresh token and mint a new access JWT.
func (s *Server) handleAuthRefresh(w http.ResponseWriter, r *http.Request) {
	var req refreshRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, r, http.StatusBadRequest, "bad_json", "Request body is not valid JSON.", nil)
		return
	}
	if len(req.RefreshToken) < 32 {
		writeError(w, r, http.StatusUnprocessableEntity, "validation_failed", "refresh_token is required.",
			map[string]string{"refresh_token": "must be at least 32 characters"})
		return
	}
	rot, err := s.Refresh.Rotate(r.Context(), req.RefreshToken, s.Cfg.RefreshTTL, s.Cfg.RefreshFamilyMax)
	if errors.Is(err, auth.ErrInvalidRefresh) {
		writeError(w, r, http.StatusUnauthorized, "invalid_refresh_token", "Session is not valid. Sign in again.", nil)
		return
	}
	if errors.Is(err, auth.ErrRefreshExpired) {
		writeError(w, r, http.StatusUnauthorized, "refresh_expired", "Session expired. Sign in again.", nil)
		return
	}
	if errors.Is(err, auth.ErrRefreshReused) {
		writeError(w, r, http.StatusUnauthorized, "refresh_reused", "Session was already used. Sign in again.", nil)
		return
	}
	if err != nil {
		s.Log.Error("refresh rotate failed", "error", err.Error())
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not refresh the session.", nil)
		return
	}
	user, err := s.loadUser(r.Context(), rot.UserID)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the profile.", nil)
		return
	}
	access, err := s.mintToken(user, rot.FamilyID)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not sign the session.", nil)
		return
	}
	writeJSON(w, http.StatusOK, authEnvelope{
		AccessToken:      access,
		RefreshToken:     rot.Token,
		TokenType:        "Bearer",
		ExpiresIn:        int(s.Cfg.AccessTTL.Seconds()),
		RefreshExpiresIn: int(time.Until(rot.ExpiresAt).Seconds()),
	})
}

// POST /v1/auth/logout — revoke the refresh token family.
func (s *Server) handleAuthLogout(w http.ResponseWriter, r *http.Request) {
	var req refreshRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, r, http.StatusBadRequest, "bad_json", "Request body is not valid JSON.", nil)
		return
	}
	if req.RefreshToken != "" {
		if err := s.Refresh.RevokeByToken(r.Context(), req.RefreshToken); err != nil {
			s.Log.Error("logout revoke failed", "error", err.Error())
		}
	}
	w.WriteHeader(http.StatusNoContent)
}

// GET /v1/me — own profile read from the database.
func (s *Server) handleMe(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	user, err := s.loadUser(r.Context(), claims.Subject)
	if errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusUnauthorized, "unauthenticated", "Account no longer exists.", nil)
		return
	}
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the profile.", nil)
		return
	}
	writeJSON(w, http.StatusOK, user)
}
