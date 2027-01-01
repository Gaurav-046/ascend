package config

import (
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"
)

// Config is the full runtime configuration, loaded from environment variables.
// Load fails fast on missing or malformed values (see docs/backend-architecture.md 10).
type Config struct {
	AppEnv      string
	HTTPAddr    string
	DatabaseURL string

	SupabaseURL     string
	SupabaseAnonKey string

	JWTSecret   []byte
	JWTIssuer   string
	JWTAudience string
	AccessTTL   time.Duration

	RefreshTTL       time.Duration
	RefreshFamilyMax time.Duration

	IntentHMACKey     []byte
	IntentTTL         time.Duration
	AdMaxIntentAge    time.Duration
	AdUnit            string
	AdDailyCap        int
	AdMinWatchSeconds int
	VelocityMinGap    time.Duration
	VelocityMaxPer10  int

	StripeSecretKey     string
	StripeWebhookSecret string
	StripePriceMonth    string
	StripePriceYear     string
	StripePortalReturn  string
	StripeSuccessURL    string
	StripeCancelURL     string

	IPHashKey      []byte
	LogLevel       string
	AllowedOrigins []string
}

// Load reads the environment. Only DATABASE_URL is strictly required: the
// service starts without optional providers (Stripe, AdMob) and disables the
// routes that need them. Auth needs SUPABASE_URL and SUPABASE_ANON_KEY.
func Load() (*Config, error) {
	c := &Config{
		AppEnv:              env("APP_ENV", "development"),
		HTTPAddr:            env("HTTP_ADDR", ""),
		DatabaseURL:         os.Getenv("DATABASE_URL"),
		SupabaseURL:         strings.TrimRight(os.Getenv("SUPABASE_URL"), "/"),
		SupabaseAnonKey:     os.Getenv("SUPABASE_ANON_KEY"),
		JWTIssuer:           env("JWT_ISSUER", "https://api.ascend.app"),
		JWTAudience:         env("JWT_AUDIENCE", "ascend-app"),
		AdUnit:              env("AD_UNIT_ID", "rewarded_ascend"),
		StripeSecretKey:     os.Getenv("STRIPE_SECRET_KEY"),
		StripeWebhookSecret: os.Getenv("STRIPE_WEBHOOK_SECRET"),
		StripePriceMonth:    env("STRIPE_PRICE_MONTH", ""),
		StripePriceYear:     env("STRIPE_PRICE_YEAR", ""),
		StripePortalReturn:  env("STRIPE_PORTAL_RETURN_URL", "ascend://billing"),
		StripeSuccessURL:    env("STRIPE_SUCCESS_URL", "https://ascend.app/billing/success"),
		StripeCancelURL:     env("STRIPE_CANCEL_URL", "https://ascend.app/billing/cancel"),
		LogLevel:            env("LOG_LEVEL", "info"),
	}
	if c.DatabaseURL == "" {
		return nil, errors.New("DATABASE_URL is required")
	}
	if port := os.Getenv("PORT"); port != "" {
		c.HTTPAddr = ":" + port
	}
	if c.HTTPAddr == "" {
		c.HTTPAddr = env("HTTP_ADDR", ":8080")
	}

	jwtSecret := os.Getenv("JWT_SECRET")
	if len(jwtSecret) < 32 {
		return nil, errors.New("JWT_SECRET is required and must be at least 32 characters")
	}
	c.JWTSecret = []byte(jwtSecret)

	intentKey := os.Getenv("INTENT_HMAC_KEY")
	if intentKey == "" {
		// Derive a separate key from JWT_SECRET when not set explicitly.
		intentKey = "ascend-intent:" + jwtSecret
	}
	c.IntentHMACKey = []byte(intentKey)

	ipKey := os.Getenv("IP_HASH_KEY")
	if ipKey == "" {
		ipKey = "ascend-ip:" + jwtSecret
	}
	c.IPHashKey = []byte(ipKey)

	var err error
	if c.AccessTTL, err = envDuration("ACCESS_TTL", 600*time.Second); err != nil {
		return nil, err
	}
	if c.RefreshTTL, err = envDuration("REFRESH_TTL", 30*24*time.Hour); err != nil {
		return nil, err
	}
	if c.RefreshFamilyMax, err = envDuration("REFRESH_FAMILY_MAX", 90*24*time.Hour); err != nil {
		return nil, err
	}
	if c.IntentTTL, err = envDuration("INTENT_TTL", 300*time.Second); err != nil {
		return nil, err
	}
	if c.AdMaxIntentAge, err = envDuration("AD_MAX_INTENT_AGE", 30*time.Minute); err != nil {
		return nil, err
	}
	if c.VelocityMinGap, err = envDuration("VELOCITY_MIN_GAP", 20*time.Second); err != nil {
		return nil, err
	}
	if c.AdDailyCap, err = envInt("AD_DAILY_CAP", 5); err != nil {
		return nil, err
	}
	if c.AdMinWatchSeconds, err = envInt("AD_MIN_WATCH_SECONDS", 15); err != nil {
		return nil, err
	}
	if c.VelocityMaxPer10, err = envInt("VELOCITY_MAX_PER_10MIN", 5); err != nil {
		return nil, err
	}
	if origins := os.Getenv("ALLOWED_ORIGINS"); origins != "" {
		for _, o := range strings.Split(origins, ",") {
			if o = strings.TrimSpace(o); o != "" {
				c.AllowedOrigins = append(c.AllowedOrigins, o)
			}
		}
	}
	return c, nil
}

func env(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
}

func envDuration(name string, fallback time.Duration) (time.Duration, error) {
	raw := os.Getenv(name)
	if raw == "" {
		return fallback, nil
	}
	d, err := time.ParseDuration(raw)
	if err != nil || d <= 0 {
		return 0, fmt.Errorf("%s: invalid duration %q", name, raw)
	}
	return d, nil
}

func envInt(name string, fallback int) (int, error) {
	raw := os.Getenv(name)
	if raw == "" {
		return fallback, nil
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 0 {
		return 0, fmt.Errorf("%s: invalid number %q", name, raw)
	}
	return n, nil
}
