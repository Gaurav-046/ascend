package auth

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"ascend/backend/internal/config"
)

func setMonetization(t *testing.T, on bool) {
	t.Helper()
	old := config.MonetizationEnabled
	config.MonetizationEnabled = on
	t.Cleanup(func() { config.MonetizationEnabled = old })
}

func TestHasPremiumTestingPhaseAlwaysTrue(t *testing.T) {
	setMonetization(t, false)
	now := time.Now()
	if !HasPremium(PremiumClaims{}, now) {
		t.Fatal("flag off: expected premium for empty claims")
	}
	if !HasPremium(PremiumClaims{Premium: false, PremiumUntil: now.Add(-time.Hour)}, now) {
		t.Fatal("flag off: expected premium even with expired claim")
	}
}

func TestHasPremiumMonetizationOn(t *testing.T) {
	setMonetization(t, true)
	now := time.Now()
	cases := []struct {
		name   string
		claims PremiumClaims
		want   bool
	}{
		{"no flag", PremiumClaims{}, false},
		{"premium, no expiry", PremiumClaims{Premium: true}, false},
		{"premium, expired", PremiumClaims{Premium: true, PremiumUntil: now.Add(-time.Minute)}, false},
		{"premium, future", PremiumClaims{Premium: true, PremiumUntil: now.Add(time.Hour)}, true},
	}
	for _, tc := range cases {
		if got := HasPremium(tc.claims, now); got != tc.want {
			t.Errorf("%s: got %v, want %v", tc.name, got, tc.want)
		}
	}
}

func TestRequirePremium(t *testing.T) {
	next := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})
	noClaims := func(*http.Request) (PremiumClaims, bool) { return PremiumClaims{}, false }
	notPremium := func(*http.Request) (PremiumClaims, bool) {
		return PremiumClaims{Premium: false}, true
	}
	premium := func(*http.Request) (PremiumClaims, bool) {
		return PremiumClaims{Premium: true, PremiumUntil: time.Now().Add(time.Hour)}, true
	}
	serve := func(claimsFrom func(*http.Request) (PremiumClaims, bool)) int {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodGet, "/v1/protected", nil)
		RequirePremium(claimsFrom, next).ServeHTTP(rec, req)
		return rec.Code
	}

	setMonetization(t, false)
	if code := serve(notPremium); code != http.StatusNoContent {
		t.Errorf("flag off, signed in: got %d, want 204", code)
	}
	if code := serve(noClaims); code != http.StatusUnauthorized {
		t.Errorf("flag off, no claims: got %d, want 401", code)
	}

	setMonetization(t, true)
	if code := serve(premium); code != http.StatusNoContent {
		t.Errorf("flag on, premium: got %d, want 204", code)
	}
	if code := serve(notPremium); code != http.StatusForbidden {
		t.Errorf("flag on, not premium: got %d, want 403", code)
	}
}
