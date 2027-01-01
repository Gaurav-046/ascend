package auth

import (
	"context"
	"errors"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// Claims are the Ascend access JWT claims (docs/backend-architecture.md 2.2).
type Claims struct {
	jwt.RegisteredClaims
	Sid          string     `json:"sid"`
	Typ          string     `json:"typ"`
	Premium      bool       `json:"premium"`
	PremiumUntil *time.Time `json:"premium_until"`
	Lvl          int        `json:"lvl"`
	Rank         string     `json:"rank"`
}

// MintInput is everything needed to sign an access token.
type MintInput struct {
	Secret       []byte
	Issuer       string
	Audience     string
	TTL          time.Duration
	UserID       string
	FamilyID     string
	Premium      bool
	PremiumUntil *time.Time
	Level        int
	Rank         string
	Now          time.Time
}

// MintAccessToken signs a short-lived HS256 access JWT.
func MintAccessToken(in MintInput) (string, error) {
	now := in.Now
	if now.IsZero() {
		now = time.Now().UTC()
	}
	claims := Claims{
		RegisteredClaims: jwt.RegisteredClaims{
			Issuer:    in.Issuer,
			Audience:  jwt.ClaimStrings{in.Audience},
			Subject:   in.UserID,
			ID:        newJTI(),
			IssuedAt:  jwt.NewNumericDate(now),
			NotBefore: jwt.NewNumericDate(now),
			ExpiresAt: jwt.NewNumericDate(now.Add(in.TTL)),
		},
		Sid:          in.FamilyID,
		Typ:          "access",
		Premium:      in.Premium,
		PremiumUntil: in.PremiumUntil,
		Lvl:          in.Level,
		Rank:         in.Rank,
	}
	return jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString(in.Secret)
}

// ParseAccessToken verifies signature, issuer, audience and expiry.
func ParseAccessToken(secret []byte, issuer, audience, raw string) (*Claims, error) {
	claims := &Claims{}
	_, err := jwt.ParseWithClaims(raw, claims, func(t *jwt.Token) (any, error) {
		if t.Method != jwt.SigningMethodHS256 {
			return nil, errors.New("unexpected signing method")
		}
		return secret, nil
	}, jwt.WithIssuer(issuer), jwt.WithAudience(audience), jwt.WithValidMethods([]string{"HS256"}), jwt.WithExpirationRequired())
	if err != nil {
		return nil, err
	}
	if claims.Typ != "access" || claims.Subject == "" {
		return nil, errors.New("invalid token claims")
	}
	return claims, nil
}

// PremiumClaimsOf converts token claims to the premium gate view.
func (c *Claims) PremiumClaimsOf() PremiumClaims {
	pc := PremiumClaims{Premium: c.Premium}
	if c.PremiumUntil != nil {
		pc.PremiumUntil = *c.PremiumUntil
	}
	return pc
}

type claimsKey struct{}

// WithClaims stores verified token claims on a context.
func WithClaims(ctx context.Context, c *Claims) context.Context {
	return context.WithValue(ctx, claimsKey{}, c)
}

// ClaimsFrom returns the verified claims stored by the auth middleware.
func ClaimsFrom(ctx context.Context) (*Claims, bool) {
	c, ok := ctx.Value(claimsKey{}).(*Claims)
	return c, ok && c != nil
}

// ClaimsFromRequest adapts ClaimsFrom to the RequirePremium signature.
func ClaimsFromRequest(r interface{ Context() context.Context }) (PremiumClaims, bool) {
	c, ok := ClaimsFrom(r.Context())
	if !ok {
		return PremiumClaims{}, false
	}
	return c.PremiumClaimsOf(), true
}
