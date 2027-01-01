// Package config holds backend-wide feature flags for Ascend.
//
// NOTE: Stage 3 delivered the backend as a design document only
// (docs/backend-architecture.md); no Go module exists in the repository yet.
// This file is the single, clearly marked place the backend premium checks
// read. Move it into the real Go module when the backend code lands.
package config

import (
	"os"
	"strconv"
)

// DefaultMonetizationEnabled is the testing-phase default.
//
// MONETIZATION FLAG
// -----------------
// false = testing build. The app is fully free and fully unlocked:
//   - every authenticated user is treated as premium (HasPremium returns true)
//   - no ad reward or subscription state is required for any feature
//   - the database tables ad_reward_events / premium_balance / subscriptions
//     stay in place, untouched; they are simply not written to
//   - ad SSV and Stripe webhook handlers should answer 404/503 while this is off
//
// true = monetization on. Premium checks read the signed JWT premium claim
// and its expiry again. No other code change is needed.
const DefaultMonetizationEnabled = false

// MonetizationEnabled is the live flag. It defaults to
// DefaultMonetizationEnabled and can be overridden with the environment
// variable MONETIZATION_ENABLED=true|false (for example in staging or tests).
var MonetizationEnabled = envBool("MONETIZATION_ENABLED", DefaultMonetizationEnabled)

// AllFeaturesUnlocked is the inverse view used by handlers that want to skip
// credit counting and ad prompts completely while monetization is off.
// It is a function (not a var) so tests and hot-reload of the flag stay correct.
func AllFeaturesUnlocked() bool { return !MonetizationEnabled }

func envBool(name string, fallback bool) bool {
	raw, ok := os.LookupEnv(name)
	if !ok || raw == "" {
		return fallback
	}
	v, err := strconv.ParseBool(raw)
	if err != nil {
		return fallback
	}
	return v
}
