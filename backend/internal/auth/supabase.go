package auth

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
)

// ErrInvalidSupabaseToken means Supabase rejected or did not know the token.
var ErrInvalidSupabaseToken = errors.New("invalid_supabase_token")

// SupabaseUser is the identity Supabase Auth returns for a valid token.
type SupabaseUser struct {
	ID          string
	Email       string
	DisplayName string
}

// SupabaseClient is a small Auth REST client (no SDK).
type SupabaseClient struct {
	BaseURL string
	AnonKey string
	HTTP    *http.Client
}

func (c *SupabaseClient) do(ctx context.Context, method, path string, body any, bearer string) (int, map[string]any, error) {
	var buf io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return 0, nil, err
		}
		buf = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, strings.TrimRight(c.BaseURL, "/")+path, buf)
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("apikey", c.AnonKey)
	req.Header.Set("Content-Type", "application/json")
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	} else {
		req.Header.Set("Authorization", "Bearer "+c.AnonKey)
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	out := map[string]any{}
	if len(data) > 0 {
		_ = json.Unmarshal(data, &out)
	}
	return resp.StatusCode, out, nil
}

// VerifyToken checks a Supabase access token with GET /auth/v1/user.
func (c *SupabaseClient) VerifyToken(ctx context.Context, token string) (*SupabaseUser, error) {
	if c.BaseURL == "" || c.AnonKey == "" {
		return nil, fmt.Errorf("supabase is not configured")
	}
	status, out, err := c.do(ctx, http.MethodGet, "/auth/v1/user", nil, token)
	if err != nil {
		return nil, err
	}
	if status != http.StatusOK {
		return nil, ErrInvalidSupabaseToken
	}
	id, _ := out["id"].(string)
	if id == "" {
		return nil, ErrInvalidSupabaseToken
	}
	u := &SupabaseUser{ID: id, Email: stringOf(out["email"]), DisplayName: "Hunter"}
	if md, ok := out["user_metadata"].(map[string]any); ok {
		for _, k := range []string{"display_name", "full_name", "name"} {
			if v, _ := md[k].(string); strings.TrimSpace(v) != "" {
				u.DisplayName = limit(strings.TrimSpace(v), 60)
				break
			}
		}
	}
	return u, nil
}

// SignUp creates an account through Supabase Auth.
func (c *SupabaseClient) SignUp(ctx context.Context, email, password, displayName string) (int, map[string]any, error) {
	body := map[string]any{"email": email, "password": password}
	if displayName != "" {
		body["data"] = map[string]any{"display_name": displayName}
	}
	return c.do(ctx, http.MethodPost, "/auth/v1/signup", body, "")
}

// SignInWithPassword logs in through Supabase Auth.
func (c *SupabaseClient) SignInWithPassword(ctx context.Context, email, password string) (int, map[string]any, error) {
	return c.do(ctx, http.MethodPost, "/auth/v1/token?grant_type=password",
		map[string]string{"email": email, "password": password}, "")
}

func stringOf(v any) string {
	s, _ := v.(string)
	return s
}

func limit(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n]
}
