// Package auth holds the backend premium gate.
//
// NOTE: Stage 3 delivered the backend as a design document only
// (docs/backend-architecture.md); no Go module exists in the repository yet.
// HasPremium is the single premium check every gate (RequirePremium and any
// handler-level check) must call. Move this file into the real Go module when
// the backend code lands.
//
// MONETIZATION FLAG: the gate short-circuits to "always premium" while
// config.MonetizationEnabled is false (testing phase). The premium_until and
// credits checks are kept below and run again as soon as the flag is flipped
// to true, so re-enabling is a flag flip, not a rewrite.
package auth

import (
	"net/http"
	"time"

	"ascend/backend/internal/config"
)

// PremiumClaims are the premium fields of the signed access token
// (see docs/backend-architecture.md section 2.2).
type PremiumClaims struct {
	Premium      bool
	PremiumUntil time.Time
}

// HasPremium reports whether the caller may use premium features.
//
// Testing phase: while config.MonetizationEnabled is false, every
// authenticated caller is premium. The caller must still be authenticated
// (RequirePremium rejects missing claims with 401 before this check).
//
// Monetization on: the signed claim must say premium and must not be expired.
// The claim is a cache; money-like actions still re-read the database inside
// their transaction (unchanged from Stage 3).
func HasPremium(claims PremiumClaims, now time.Time) bool {
	if !config.MonetizationEnabled {
		return true
	}
	if !claims.Premium {
		return false
	}
	return claims.PremiumUntil.After(now)
}

// RequirePremium wraps a handler behind the premium gate.
//
// claimsFrom reads the verified token claims that the upstream auth middleware
// stored in the request context. While monetization is off the gate lets every
// authenticated request through; unauthenticated requests still get 401.
func RequirePremium(
	claimsFrom func(*http.Request) (PremiumClaims, bool),
	next http.Handler,
) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		claims, ok := claimsFrom(r)
		if !ok {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = w.Write([]byte(`{"error":"unauthorized"}`))
			return
		}
		if !HasPremium(claims, time.Now()) {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusForbidden)
			_, _ = w.Write([]byte(`{"error":"premium_required"}`))
			return
		}
		next.ServeHTTP(w, r)
	})
}
