package auth

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// Refresh errors. Handlers map them to 401 responses.
var (
	ErrInvalidRefresh = errors.New("invalid_refresh_token")
	ErrRefreshExpired = errors.New("refresh_expired")
	ErrRefreshReused  = errors.New("refresh_reused")
)

// RefreshStore persists rotating refresh tokens (migration 0006).
type RefreshStore struct{ DB *pgxpool.Pool }

// IssuedToken is a freshly issued refresh token.
type IssuedToken struct {
	Token     string
	FamilyID  string
	ExpiresAt time.Time
}

// RotatedToken is the result of a successful rotation.
type RotatedToken struct {
	UserID    string
	FamilyID  string
	Token     string
	ExpiresAt time.Time
}

// Issue creates a new token family for a login.
func (s *RefreshStore) Issue(ctx context.Context, userID string, ttl time.Duration) (*IssuedToken, error) {
	raw, err := NewOpaqueToken()
	if err != nil {
		return nil, err
	}
	expires := time.Now().UTC().Add(ttl)
	var familyID string
	err = s.DB.QueryRow(ctx,
		`insert into public.refresh_tokens (user_id, family_id, token_hash, expires_at)
		 values ($1, gen_random_uuid(), $2, $3)
		 returning family_id`,
		userID, TokenHash(raw), expires,
	).Scan(&familyID)
	if err != nil {
		return nil, err
	}
	return &IssuedToken{Token: raw, FamilyID: familyID, ExpiresAt: expires}, nil
}

// Rotate consumes one refresh token and issues its successor. Reuse of an
// already rotated token revokes the whole family.
func (s *RefreshStore) Rotate(ctx context.Context, raw string, ttl, familyMax time.Duration) (*RotatedToken, error) {
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer func() { _ = tx.Rollback(ctx) }()

	var (
		id        string
		userID    string
		familyID  string
		revokedAt *time.Time
		expiresAt time.Time
		rotatedAt *time.Time
	)
	err = tx.QueryRow(ctx,
		`select id, user_id::text, family_id::text, revoked_at, expires_at, rotated_at
		 from public.refresh_tokens
		 where token_hash = $1
		 for update`,
		TokenHash(raw),
	).Scan(&id, &userID, &familyID, &revokedAt, &expiresAt, &rotatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrInvalidRefresh
	}
	if err != nil {
		return nil, err
	}
	now := time.Now().UTC()
	if revokedAt != nil {
		return nil, ErrInvalidRefresh
	}
	if rotatedAt != nil {
		// Token reuse: revoke every token in the family.
		if _, err := tx.Exec(ctx,
			`update public.refresh_tokens set revoked_at = $2
			 where family_id = $1 and revoked_at is null`, familyID, now); err != nil {
			return nil, err
		}
		if err := tx.Commit(ctx); err != nil {
			return nil, err
		}
		return nil, ErrRefreshReused
	}
	var familyStart time.Time
	if err := tx.QueryRow(ctx,
		`select min(issued_at) from public.refresh_tokens where family_id = $1`, familyID,
	).Scan(&familyStart); err != nil {
		return nil, err
	}
	familyEnd := familyStart.Add(familyMax)
	if !expiresAt.After(now) || !familyEnd.After(now) {
		return nil, ErrRefreshExpired
	}

	newRaw, err := NewOpaqueToken()
	if err != nil {
		return nil, err
	}
	newExpiry := now.Add(ttl)
	if newExpiry.After(familyEnd) {
		newExpiry = familyEnd
	}
	var newID string
	if err := tx.QueryRow(ctx,
		`insert into public.refresh_tokens (user_id, family_id, token_hash, expires_at)
		 values ($1, $2, $3, $4) returning id`,
		userID, familyID, TokenHash(newRaw), newExpiry,
	).Scan(&newID); err != nil {
		return nil, err
	}
	if _, err := tx.Exec(ctx,
		`update public.refresh_tokens set rotated_at = $2, replaced_by = $3 where id = $1`,
		id, now, newID); err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	return &RotatedToken{UserID: userID, FamilyID: familyID, Token: newRaw, ExpiresAt: newExpiry}, nil
}

// RevokeByToken revokes the whole family of a refresh token. Unknown tokens
// are ignored (logout is idempotent).
func (s *RefreshStore) RevokeByToken(ctx context.Context, raw string) error {
	_, err := s.DB.Exec(ctx,
		`update public.refresh_tokens set revoked_at = now()
		 where revoked_at is null
		   and family_id = (select family_id from public.refresh_tokens where token_hash = $1)`,
		TokenHash(raw))
	return err
}
