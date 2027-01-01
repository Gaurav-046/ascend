# Ascend — Go Backend Architecture (Stage 3)

Design for the Ascend API service. It owns sessions, the XP engine, quests, the
player card, ad-reward credits, premium access and Stripe sync.
Schema: `docs/database-schema.md` plus migrations 0006 and 0007 (see section 11).

---

## 1. Architecture

```mermaid
flowchart LR
    subgraph Clients
        APP[Mobile app iOS / Android]
    end

    subgraph Edge
        LB[TLS load balancer / API gateway]
    end

    subgraph Go["Go API service (chi)"]
        MW[Middleware chain<br/>request id, logging, recovery,<br/>IP limit, auth JWT, user limit,<br/>route limit, validation]
        H[Handlers]
        SVC[Domain services<br/>auth, xp, quests, player,<br/>ads, billing]
        RL[(Rate limiter store<br/>in-memory GCRA<br/>or Redis)]
        MW --> H --> SVC
        MW <--> RL
    end

    subgraph External
        SB[Supabase Auth]
        STR[Stripe]
        GGL[AdMob SSV callback<br/>Google]
    end

    PDB[(PostgreSQL<br/>Supabase Postgres)]
    RD[(Redis, optional)]

    APP -->|HTTPS JSON + Bearer JWT| LB --> MW
    SVC -->|pgx pool / sqlc| PDB
    SVC -->|JWKS verify| SB
    SVC -->|Checkout, Portal,<br/>Subscriptions API| STR
    SVC -->|verify ECDSA with<br/>Google public keys| GGL
    STR -->|webhook POST| LB
    GGL -->|SSV GET| LB
    RL -.-> RD
```

### Description

- **One stateless Go binary** (`api`) behind a TLS load balancer. Any number of
  replicas can run. All state is in PostgreSQL (session rotation, rate limiter
  state only when Redis is configured).
- **Router:** `chi/v5`. Thin handlers, one file per resource. Routes grouped by
  rate-limit and auth class.
- **Database:** `pgx/v5` pool and `sqlc`-generated queries
  (`db/queries/*.sql` → `internal/store`). The service connects with the
  Supabase `service_role` (server only) or a dedicated `ascend_api` role with
  the same grants. Every user-scoped query takes the user id from the verified
  JWT as its first parameter and never from the request body.
- **Identity:** Supabase Auth handles signup, login, OAuth, OTP and password
  reset. The Go service exchanges a Supabase access token for its own 10-minute
  access JWT and a rotating refresh token (section 2).
- **Validation:** `go-playground/validator/v10` on every request body, query
  struct and path param (section 4).
- **Rate limiting:** token bucket, applied per IP and per user, with strict
  buckets on auth, ad-reward, redeem and billing routes (section 3).
- **Ad rewards:** Google AdMob server-to-server callbacks verified with
  AdMob's ECDSA signature, our own signed claim intent, transaction-id dedupe,
  velocity checks and a daily cap of 5 credited views (section 5).
- **Billing:** Stripe Checkout + Billing Portal links created by the server.
  A signed webhook handler is the only writer of subscription state
  (section 6).
- **Logs:** `log/slog` JSON to stdout, explicit fields only, no tokens, no
  payment data, no raw secrets (section 8).

### Code layout

```
cmd/api/main.go               wire config, pool, router, graceful shutdown
internal/config               env parsing + validation (fail fast)
internal/httpserver           router, middleware chain, error writer
internal/ratelimit            Limiter interface, GCRA memory store, Redis store
internal/auth                 Supabase JWKS verifier, JWT issuer, refresh store
internal/validate             validator wrapper + JSON error mapping
internal/store                pgxpool + sqlc generated code
internal/xp                   XP engine (Stage 1 rules), level/rank helpers
internal/ads                  AdMob key cache, signature verify, intent token,
                              velocity rules
internal/billing              Stripe client, webhook verify, event mapping
internal/handlers             auth, workouts, sessions, xp, quests, player,
                              ads, premium, billing, webhooks, health
db/queries/*.sql              sqlc queries (sessions, xp, quests, player, ads)
db/migrations/*.sql           schema (already present)
```

### Request path

```
request
  -> RequestID + access log (method, route, status, duration, ids)
  -> Recovery (panic -> 500, no headers logged)
  -> BodyLimit (per-route, default 64 KB; webhooks 512 KB)
  -> client IP resolve (trusted proxy list only)
  -> class ip_global bucket
  -> auth (if route needs it): verify access JWT -> user id + claims
  -> class api_user bucket (when authenticated)
  -> route-specific bucket (auth_ip, ad_intent_user, redeem_user, ...)
  -> handler: bind JSON/query -> validator -> service -> store
  -> response (JSON + RateLimit headers)
```

---

## 2. Auth flow

### 2.1 Tokens

| Token | Form | Life | Storage | Notes |
|---|---|---|---|---|
| Access JWT | EdDSA (Ed25519), `kid` in header | 10 min (`ACCESS_TTL=600s`) | Client memory only | Claims below. Verified offline with JWKS. |
| Refresh token | Opaque 32 random bytes, base64url (43 chars) | 30 days sliding, family max 90 days | Client secure storage. Server stores SHA-256 hex in `refresh_tokens` | Rotated on every use. One login = one family. |

Supabase Auth remains the identity source. Signup, login, OAuth and the Supabase
session are handled by the Supabase SDK on the device. The Go service never
sees passwords. It accepts a fresh Supabase access token only at
`POST /v1/auth/session`.

### 2.2 Access JWT claims

```json
{
  "iss": "https://api.ascend.app",
  "aud": "ascend-app",
  "sub": "<user uuid>",
  "sid": "<refresh family id>",
  "jti": "<uuid>",
  "typ": "access",
  "premium": true,
  "premium_until": "2027-02-01T00:00:00Z",
  "lvl": 12,
  "rank": "D",
  "iat": 1767261600,
  "exp": 1767262200
}
```

- No email, no display name, no payment data in the token.
- `premium` and `premium_until` are computed at mint time from the database
  function `premium_access_until(sub)` (the later of `premium_balance.premium_until`
  and the live subscription period end).
- The JWT is signed by the server. The client can read it but cannot change it.
  A client-sent `premium` field, header or query param is ignored everywhere.

### 2.3 Premium claim rules

| Rule | Detail |
|---|---|
| Never from client state | No endpoint accepts premium, plan, credits or payment status from the request body |
| Short-lived | A claim is valid for at most 10 minutes |
| Fresh mint on change | `POST /v1/premium/redeem` returns a new access token in the response. Stripe changes take effect on the next `/v1/auth/refresh` (at most 10 minutes) |
| Gate check | `RequirePremium` checks `premium == true && premium_until > now` on the signed claim. **Testing phase override:** while `config.MonetizationEnabled` is false (`backend/internal/config/feature_flags.go`, env `MONETIZATION_ENABLED`, default false), `HasPremium` short-circuits to true for every authenticated user and ads/subscription webhooks are off |
| Money-like actions | Redeem and reward endpoints also re-read the database inside the transaction. The claim is a cache, not the source of truth |
| Playback/access endpoints | Player card and subscription status always read the database, never the claim |

### 2.3.1 Testing phase: monetization disabled

The single flag is `config.MonetizationEnabled` in
`backend/internal/config/feature_flags.go`. Default: `false`.

| While false | Effect |
|---|---|
| Premium gate | `auth.HasPremium(...)` returns `true` for every authenticated user. `RequirePremium` still returns 401 for missing claims, never 403 |
| Ad rewards | `/v1/ads/*`, `/v1/webhooks/admob/ssv` and `/v1/premium/redeem` are disabled (403 `monetization_disabled`) and write nothing |
| Billing | `/v1/subscription`, `/v1/billing/*` and the Stripe webhook are disabled (403 `monetization_disabled`) and write nothing |
| Database | `ad_reward_events`, `premium_balance`, `subscriptions` and their functions stay in place, untouched and never written |
| SDKs | No AdMob or Stripe SDK key or init call anywhere |

Re-enabling is a flag flip: set `MONETIZATION_ENABLED=true` (or change the
default). The checks below run again unchanged.

### 2.4 Refresh rotation and reuse detection

All steps run in one transaction with the token row locked
(`SELECT ... FOR UPDATE`):

1. Hash the presented token (SHA-256 hex) and find the row.
2. No row → 401 `invalid_refresh_token`.
3. `revoked_at` set, or family revoked → 401 `invalid_refresh_token`.
4. `expires_at <= now()` or family age > 90 days → 401 `refresh_expired`.
5. `rotated_at IS NOT NULL` → **token reuse**. Revoke the whole family
   (`revoked_at = now()` for all rows with the same `family_id`), log
   `auth.refresh_reuse` with user id and family id, return 401
   `refresh_reused`.
6. Otherwise: mark old row `rotated_at = now()`, insert a new token row in the
   same family (30-day expiry, capped at family start + 90 days), set
   `replaced_by`, then read `premium_access_until` and mint a new access JWT.

Logout (`POST /v1/auth/logout`) revokes the whole family. A lost device can be
signed out without touching other devices.

---

## 3. Rate limiting

Token bucket per key. Default store is in-memory GCRA (`golang.org/x/time/rate`
semantics) with a cleanup goroutine; when `REDIS_URL` is set, the same
`Limiter` interface uses a Redis Lua script so limits hold across replicas.
Keys never contain raw tokens or IPs: IPs are HMAC-hashed with `IP_HASH_KEY`.

Every response carries `RateLimit-Limit`, `RateLimit-Remaining`,
`RateLimit-Reset`; a 429 adds `Retry-After` (seconds) and
`{"error":{"code":"rate_limited",...}}`.

| Class | Routes | Key | Sustained | Burst |
|---|---|---|---|---|
| `ip_global` | all | client IP | 300/min | 100 |
| `auth_session_ip` | `POST /v1/auth/session` | client IP | 10/min | 5 |
| `auth_session_sub` | `POST /v1/auth/session` | Supabase `sub` (hashed) | 5/min | 3 |
| `auth_refresh_ip` | `POST /v1/auth/refresh`, `/logout` | client IP | 30/min | 10 |
| `api_user` | all authenticated routes | user id | 120/min | 40 |
| `session_write` | `POST /v1/sessions` | user id | 30/min | 10 |
| `quest_write` | `POST /v1/quests/{id}/complete` | user id | 30/min | 10 |
| `ad_intent_user` | `POST /v1/ads/reward-intent` | user id | 6/min | 3 |
| `ad_intent_ip` | `POST /v1/ads/reward-intent` | client IP | 18/min | 6 |
| `redeem_user` | `POST /v1/premium/redeem` | user id | 6/min | 3 |
| `billing_user` | `POST /v1/billing/*` | user id | 6/min | 3 |
| `webhook_ip` | AdMob SSV GET, Stripe webhook POST | client IP | 600/min | 200 |

Notes:

- Auth endpoints are limited by IP and by account (Supabase subject hash), so
  one IP cannot spray tokens and one account cannot be hammered from many IPs.
- Client IP comes from the socket peer. `X-Forwarded-For` is used only when the
  peer is inside `TRUSTED_PROXY_CIDRS`.
- Webhook buckets are generous because Google and Stripe retry; the real gate
  there is the cryptographic signature.
- The limiter checks run before any DB work.

---

## 4. API conventions and validation

- Base path `/v1`. JSON only. Timestamps are RFC 3339 UTC. IDs are UUID strings.
- Auth header: `Authorization: Bearer <access JWT>` unless marked public.
- Validation with `validator/v10`. Every body struct has tags, every query has
  a typed params struct, every `{id}` uses `uuid4`/`uuid` validation. Unknown
  JSON fields are rejected (`DisallowUnknownFields`).
- Error shape:

```json
{
  "error": {
    "code": "validation_failed",
    "message": "Request body is not valid.",
    "request_id": "req_01J...",
    "fields": { "duration_minutes": "must be between 1 and 600" }
  }
}
```

| HTTP | `code` examples | When |
|---|---|---|
| 400 | `bad_json`, `bad_query` | Body/query cannot be parsed |
| 401 | `unauthenticated`, `token_expired`, `refresh_reused` | Missing or invalid access/refresh token |
| 403 | `premium_required`, `forbidden` | Access rule or ownership |
| 404 | `not_found` | Owned resource missing (other users' ids also give 404) |
| 409 | `not_enough_credits`, `already_completed`, `not_eligible` | Business state conflict |
| 422 | `validation_failed` | Validator errors, with `fields` |
| 429 | `rate_limited` | Bucket empty, plus `Retry-After` |
| 500 / 503 | `internal_error`, `dependency_unavailable` | Unexpected failure / DB down |

- Cursor pagination: `?limit=1..100&cursor=<opaque base64url>`; response has
  `data` and `next_cursor` (`null` on the last page).
- Idempotent writes: `POST /v1/sessions` accepts `client_session_id` (UUID);
  repeating it returns 200 with the original award instead of a new award.

---

## 5. Endpoint list

### 5.1 Summary table

| # | Method | Path | Auth | Rate class | Purpose |
|---|---|---|---|---|---|
| 1 | POST | `/v1/auth/session` | public (Supabase token in body) | auth_session_ip + auth_session_sub | Exchange Supabase token for Ascend tokens |
| 2 | POST | `/v1/auth/refresh` | refresh token in body | auth_refresh_ip | Rotate refresh token, mint new 10-min JWT |
| 3 | POST | `/v1/auth/logout` | refresh token in body | auth_refresh_ip | Revoke the token family |
| 4 | GET | `/v1/me` | Bearer | api_user | Own profile |
| 5 | GET | `/v1/workouts` | Bearer | api_user | Browse workout catalog |
| 6 | GET | `/v1/workouts/{id}` | Bearer | api_user | Workout detail with exercises |
| 7 | POST | `/v1/sessions` | Bearer | session_write | Log a workout session, award XP |
| 8 | GET | `/v1/sessions` | Bearer | api_user | Own session history |
| 9 | GET | `/v1/sessions/{id}` | Bearer | api_user | One own session |
| 10 | GET | `/v1/xp/events` | Bearer | api_user | Own XP ledger |
| 11 | GET | `/v1/quests/today` | Bearer | api_user | Today's quests (assigns if needed) |
| 12 | POST | `/v1/quests/{id}/complete` | Bearer | quest_write | Complete a quest, award XP |
| 13 | GET | `/v1/player/card` | Bearer | api_user | Full player card |
| 14 | POST | `/v1/ads/reward-intent` | Bearer | ad_intent_user + ad_intent_ip | One-time token for a rewarded ad |
| 15 | GET | `/v1/ads/credits` | Bearer | api_user | Credit balance and daily ad cap state |
| 16 | GET | `/v1/webhooks/admob/ssv` | public, ECDSA signature | webhook_ip | AdMob server-to-server callback |
| 17 | POST | `/v1/premium/redeem` | Bearer | redeem_user | 8 credits → +7 days, fresh token |
| 18 | GET | `/v1/subscription` | Bearer | api_user | Subscription + premium status |
| 19 | POST | `/v1/billing/checkout-session` | Bearer | billing_user | Stripe Checkout URL |
| 20 | POST | `/v1/billing/portal-session` | Bearer | billing_user | Stripe Billing Portal URL |
| 21 | POST | `/v1/webhooks/stripe` | public, Stripe signature | webhook_ip | Stripe webhook sync |
| 22 | GET | `/healthz`, `/readyz` | public | ip_global | Liveness / readiness |

### 5.2 Auth endpoints

**1. POST /v1/auth/session** — no Bearer.

Request (validator tags in comments):

```json
{ "supabase_access_token": "<jwt from Supabase SDK>" }   // required, min=40, max=4096
```

Steps: limit → verify Supabase token against cached JWKS (`SUPABASE_URL`, aud
`authenticated`, exp, iss; on unknown `kid` refetch keys; fallback
`GET /auth/v1/user` with the token if JWKS check fails) → upsert `users`
(`id = sub`, display name from `user_metadata`), provision `streaks`,
`premium_balance`, four `user_stats` rows (`on conflict do nothing`) → insert
refresh token row → read `premium_access_until` → mint JWT.

Response 200:

```json
{
  "access_token": "<EdDSA JWT>",
  "refresh_token": "<43 char opaque>",
  "token_type": "Bearer",
  "expires_in": 600,
  "refresh_expires_in": 2592000,
  "user": {
    "id": "<uuid>",
    "username": "hunter_a",
    "display_name": "Hunter A",
    "timezone": "Asia/Kolkata",
    "level": 1,
    "rank": "E",
    "premium": false,
    "premium_until": null
  }
}
```

Errors: 401 `invalid_supabase_token`, 429, 503 `identity_provider_unavailable`.

**2. POST /v1/auth/refresh**

```json
{ "refresh_token": "<opaque>" }   // required, min=32, max=128
```

Response 200: same envelope as `/auth/session` without `user`.
Errors: 401 `invalid_refresh_token` / `refresh_expired` / `refresh_reused`
(family revoked), 429.

**3. POST /v1/auth/logout**

```json
{ "refresh_token": "<opaque>" }   // required, min=32, max=128
```

Response 204. Revokes the family. Idempotent (unknown token still 204).

**4. GET /v1/me** — response: same `user` object as above, read from the database.

### 5.3 Workouts and sessions

**5. GET /v1/workouts**

Query: `activity_type` (omitempty, oneof strength endurance agility circuit
hiit sprint mobility discipline), `rank` (omitempty, oneof E D C B A S),
`limit` (omitempty, min=1, max=50, default 20), `cursor` (omitempty, max=256).

Response 200:

```json
{
  "data": [
    { "id": "<uuid>", "slug": "e-rank-push-basics", "name": "Push Basics",
      "description": "...", "activity_type": "strength", "rank": "E",
      "rank_multiplier": 1.0, "estimated_minutes": 20 }
  ],
  "next_cursor": null
}
```

**6. GET /v1/workouts/{id}** — `{id}` uuid. Response 200: all summary fields plus

```json
{
  "exercises": [
    { "id": "<uuid>", "position": 1, "name": "Push-ups", "instructions": "...",
      "target_metric": "reps", "target_value": 20, "rest_seconds": 45 }
  ]
}
```

404 `not_found` for missing or non-public workouts.

**7. POST /v1/sessions** — the XP engine endpoint.

Request:

```json
{
  "client_session_id": "44444444-4444-4444-4444-444444444444",
  "workout_id": "33333333-3333-3333-3333-333333333333",
  "activity_key": "custom:push-pull-a3f9",
  "activity_type": "strength",
  "duration_minutes": 30,
  "intensity": "moderate",
  "performed_at": "2027-01-01T06:30:00Z",
  "notes": "felt strong"
}
```

Validation: `client_session_id` required uuid (idempotency key);
`workout_id` omitempty uuid, **required if `activity_key` is empty**;
`activity_key` omitempty max=128; `activity_type` required oneof (enum);
`duration_minutes` required min=1 max=600; `intensity` required oneof
light moderate hard max; `performed_at` required, `now-48h <= t <= now+5min`;
`notes` omitempty max=500.

Server-side rules (client values are checked, never trusted beyond validation):

- `workout_rank` and `R` come from the catalog row when `workout_id` is given
  (`activity_key = "workout:" + id`). Custom sessions use rank `E` (`R = 1.0`).
- `local_date` is derived on the server from `performed_at` in the user's
  `timezone`; the client never sends it.
- XP math (Stage 1): `base = 5 * minutes * I * R` → length rule (0 for
  <10 min, ×0.75 for 10–14 min) → repeat multiplier `0.6^(k-1)` from today's
  identical `activity_key` → split by stat weights → cut to remaining daily
  stat caps (strength 300, endurance 300, agility 180, discipline 120) →
  round half up.
- One transaction: advisory lock on `(user_id, local_date)` → insert session →
  insert `xp_events` (`source='workout'`, `idempotency_key='session:'+client_session_id`)
  → update `users.total_xp`, `user_stats.xp`, `streaks` → milestone checks
  (`xp_events_one_milestone_idx` makes each milestone pay once).

Response 201 (200 on idempotent replay):

```json
{
  "session": {
    "id": "<client_session_id>", "workout_id": "<uuid>", "activity_key": "workout:<id>",
    "activity_type": "strength", "duration_minutes": 30, "intensity": "moderate",
    "workout_rank": "E", "performed_at": "2027-01-01T06:30:00Z",
    "local_date": "2027-01-01", "notes": "felt strong"
  },
  "award": {
    "xp_awarded": 150,
    "breakdown": {
      "base": 150, "after_length": 150, "repeat_index": 1, "repeat_multiplier": 1.0,
      "stats": { "strength": 150, "endurance": 0, "agility": 0, "discipline": 0 },
      "capped": false, "lost_to_cap": 0
    },
    "level_before": 1, "level_after": 2, "rank_before": "E", "rank_after": "E",
    "stats": [
      { "stat": "strength", "xp_gained": 150, "level_before": 1, "level_after": 2, "level": 2 }
    ],
    "milestones": []
  }
}
```

Errors: 404 `workout_not_found`, 409 `session_already_awarded` (same
`client_session_id` with different payload), 422.

**8. GET /v1/sessions** — query `from`, `to` (RFC3339 dates, optional),
`limit` 1..50, `cursor`. Response: `{ "data": [<session summary>], "next_cursor": ... }`.

**9. GET /v1/sessions/{id}** — response: one session with `award` breakdown.

### 5.4 XP events

**10. GET /v1/xp/events** — query `limit` 1..100, `cursor`, optional `source`
oneof workout quest checkin milestone.

```json
{
  "data": [
    { "id": 1042, "source": "workout", "amount": 150,
      "stats": { "strength": 150, "endurance": 0, "agility": 0, "discipline": 0 },
      "session_id": "<uuid>", "quest_id": null, "milestone_code": null,
      "local_date": "2027-01-01", "created_at": "2027-01-01T06:31:02Z" }
  ],
  "next_cursor": "<opaque>"
}
```

### 5.5 Quests

**11. GET /v1/quests/today** — server assigns all active `daily` quests for the
user's local date if missing (`on conflict do nothing`), then returns:

```json
{
  "date": "2027-01-01",
  "quests": [
    { "user_quest_id": "<uuid>", "quest_id": "<uuid>", "code": "daily_quest",
      "title": "Daily Quest", "description": "...", "scope": "daily",
      "xp_reward": 50, "discipline_xp": 50,
      "status": "assigned", "completed_at": null }
  ]
}
```

**12. POST /v1/quests/{id}/complete** — `{id}` is `user_quest_id` (uuid). No body.

Checks: own row (404 otherwise) → `quest_date` equals user's local today and
`status = 'assigned'` (409 `not_eligible` / `already_completed`) → award in one
transaction: `xp_events` with `source='quest'` (or `'checkin'` for
`rest_day_checkin`), `idempotency_key='quest:'+id`, overall XP = `xp_reward`,
discipline XP = `discipline_xp` cut to the remaining Discipline cap, update
`user_quests` (`completed`, `completed_at`, `xp_awarded`), totals and streaks.

Response 200: `{ "quest": { ...updated quest... }, "award": { ...same award envelope as session... } }`.

### 5.6 Player card

**13. GET /v1/player/card** — reads the database; premium is not taken from
the JWT.

```json
{
  "user": {
    "id": "<uuid>", "username": "hunter_a", "display_name": "Hunter A",
    "avatar_url": null, "timezone": "Asia/Kolkata",
    "rank": "D", "level": 12, "total_xp": 7095,
    "xp_into_level": 0, "xp_for_next_level": 1110, "progress": 0.0
  },
  "stats": [
    { "stat": "strength", "level": 7, "rank": "E", "xp": 2545,
      "xp_into_level": 0, "xp_for_next_level": 760, "progress": 0.0 },
    { "stat": "endurance", "level": 5, "rank": "E", "xp": 1285, "xp_into_level": 0, "xp_for_next_level": 585, "progress": 0.0 },
    { "stat": "agility", "level": 3, "rank": "E", "xp": 500, "xp_into_level": 80, "xp_for_next_level": 380, "progress": 0.21 },
    { "stat": "discipline", "level": 4, "rank": "E", "xp": 900, "xp_into_level": 100, "xp_for_next_level": 485, "progress": 0.21 }
  ],
  "streak": { "current_days": 12, "longest_days": 21, "last_active_date": "2027-01-01" },
  "premium": {
    "active": true, "until": "2027-02-01T00:00:00Z", "source": "subscription",
    "credits": 6, "daily_ad_credits_used": 2, "daily_ad_credit_cap": 5
  }
}
```

`xp_for_next_level` is `null` at level 50. `progress` = `xp_into_level / xp_for_next_level`,
rounded to 3 decimals, `1.0` at max level. `premium.source` is
`subscription`, `credits` or `null`.

### 5.7 Ad rewards and premium credits

**14. POST /v1/ads/reward-intent** — no body. Returns the one-time token the
app passes to AdMob as `custom_data`:

```json
{
  "claim_token": "v1.<payload>.<hmac>",
  "expires_in": 300,
  "ad_unit": "rewarded_ascend",
  "min_watch_seconds": 15,
  "credits": 6,
  "daily_ad_credits_used": 2,
  "daily_ad_credit_cap": 5,
  "eligible": true
}
```

`eligible=false` when `daily_ad_credits_used >= 5` (the app can skip the ad).
`claim_token` is compact (about 150 chars, below AdMob `custom_data` limit):
`{"u": "<uuid>", "n": "<nonce uuid>", "t": <unix seconds>}` HMAC-SHA256 with
`INTENT_HMAC_KEY`. Token TTL 5 minutes; a callback older than
`AD_MAX_INTENT_AGE=30m` is rejected.

**15. GET /v1/ads/credits**

```json
{ "credits": 6, "lifetime_credits": 16, "lifetime_redeemed": 8,
  "credits_to_premium": 8, "premium_until": "2027-01-15T09:00:00Z",
  "daily_ad_credits_used": 2, "daily_ad_credit_cap": 5 }
```

**16. GET /v1/webhooks/admob/ssv** — public. See section 6.
Response 200: `{"status":"credited"|"rejected"|"duplicate"|"capped"}` with empty
sensitive detail. Not called by the app.

**17. POST /v1/premium/redeem** — no body. Calls `redeem_premium_credits()`,
which spends 8 credits for +7 days stacked on `max(premium_until, now())`.

Response 200:

```json
{
  "credits": 0,
  "premium_until": "2027-01-22T09:00:00Z",
  "access_token": "<fresh JWT with premium claim>",
  "expires_in": 600
}
```

The refresh token stays the same. Errors: 409 `not_enough_credits` (message
includes `credits_needed`), 429.

### 5.8 Subscription and billing

**18. GET /v1/subscription** — own subscription rows plus premium state:

```json
{
  "subscription": {
    "status": "active", "plan_interval": "month",
    "current_period_end": "2027-02-01T00:00:00Z",
    "cancel_at_period_end": false, "provider_sub_id": "sub_••••1234"
  },
  "premium": { "active": true, "until": "2027-02-01T00:00:00Z", "source": "subscription" },
  "credits": { "credits": 6, "premium_until": null }
}
```

The most recent subscription row is returned; `subscription` is `null` when
the user never subscribed. Stripe ids are masked in responses.

**19. POST /v1/billing/checkout-session**

```json
{ "plan": "month" }   // required, oneof month year
```

Server maps `plan` to `STRIPE_PRICE_MONTH` / `STRIPE_PRICE_YEAR`, creates a
Checkout Session (`mode=subscription`, `client_reference_id=user id`,
`subscription_data.metadata.user_id=user id`, existing Stripe customer if
known). Response 200: `{ "url": "https://checkout.stripe.com/c/pay/...", "expires_at": "..." }`.
The plan price is never taken from the client.

**20. POST /v1/billing/portal-session** — no body. Response 200:
`{ "url": "https://billing.stripe.com/p/session/..." }`. 409 `not_eligible`
when the user has no Stripe customer.

**21. POST /v1/webhooks/stripe** — public, signature verified. See section 7.

---

## 6. AdMob S2S reward verification flow

AdMob calls a URL that we register in the AdMob console. It is a **GET** with
query params: `ad_network`, `ad_unit`, `custom_data`, `reward_amount`,
`reward_item`, `timestamp` (ms), `transaction_id`, `user_id`, `signature`,
`key_id`.

### 6.1 Signature validation

1. Take the raw query string exactly as received.
2. The signed content is everything before `&signature=`.
3. Read `signature` (base64url) and `key_id` from the rest.
4. Look up the ECDSA public key (PEM) for `key_id` from
   `https://www.gstatic.com/admob/reward/verifier-keys.json`. Cache keys for
   12 hours in memory; refetch on an unknown `key_id` (rate-limited to once
   per minute); keys rotate about daily.
5. Verify ECDSA P-256 / SHA-256 over the signed content with that key.
   Invalid signature → **403**, log `ads.ssv_bad_signature`, no DB write.

### 6.2 Checks after the signature passes

| Order | Check | Result on failure |
|---|---|---|
| 1 | Required params present, sizes limited (raw query ≤ 8 KB, `transaction_id` ≤ 128, `custom_data` ≤ 256) | 400, no DB write |
| 2 | `custom_data` decodes, HMAC valid, `t` not older than `AD_MAX_INTENT_AGE`, user exists | 200 `rejected`, log `ads.ssv_bad_intent` |
| 3 | Velocity A: `timestamp_ms - intent.t >= AD_MIN_WATCH_SECONDS * 1000` (15 s, the shortest rewarded video we serve) | Log event as `rejected`, 200 `rejected` |
| 4 | Velocity B: previous credited view for this user ended less than `VELOCITY_MIN_GAP` (20 s) ago | Log `rejected`, 200 `rejected` |
| 5 | Velocity C: 5 or more `credited` views in the last 10 minutes (on top of the daily cap of 5) | Log `rejected`, 200 `rejected` |
| 6 | `record_verified_ad_reward()` with `p_claim_intent_id = nonce` | Duplicate → 200 `duplicate`; cap reached → 200 `capped` |

`local_date` for the cap comes from the user's `timezone` and the callback
time. The daily cap of **5 credited views per user per local day** is enforced
inside the database function; the API reads the same constant from
`AD_DAILY_CAP`.

`ad_reward_events.raw_payload` stores only sanitized audit fields:
`{"reward_item":"...","reward_amount":"...","ssv_timestamp":1767261600000,"intent_age_ms":18230,"flags":[]}`.
No signature, no full query string.

### 6.3 Velocity flag handling

Flagged views are inserted directly by the service as `status='rejected'`
(same table, `on conflict do nothing` on network + txn id) with `flags` in
`raw_payload`. They pay 0 credits and count for nothing. A flagged user keeps
normal eligibility. If rejections for one user exceed 3 in 24 hours, the
service sets a Redis/DB flag that makes `/v1/ads/reward-intent` return
`eligible=false` for 24 hours and logs `ads.velocity_block`.

### 6.4 Response codes to AdMob

| Situation | HTTP | Why |
|---|---|---|
| Credited, capped, duplicate, rejected by business rule | 200 | AdMob stops retrying; the outcome is final |
| Malformed query | 400 | Not retryable |
| Bad signature | 403 | Not from Google |
| DB or key-fetch outage | 503 | AdMob retries; dedupe makes retries safe |

### 6.5 Sequence

```mermaid
sequenceDiagram
    autonumber
    participant App
    participant API as Go API
    participant GGL as AdMob SSV (Google)
    participant DB as PostgreSQL

    App->>API: POST /v1/ads/reward-intent (Bearer)
    API->>API: rate limits (ad_intent_user, ad_intent_ip)
    API->>DB: count credited views today, read balance
    API-->>App: claim_token (u, n, t + HMAC), ad_unit, expires_in=300
    App->>GGL: show rewarded ad with custom_data = claim_token
    Note over App,GGL: user watches the full video (>= 15 s)
    GGL->>API: GET /v1/webhooks/admob/ssv?ad_network=...&custom_data=...&transaction_id=...&signature=...&key_id=...
    API->>API: rate limit (webhook_ip)
    API->>GGL: fetch verifier keys (cached, by key_id)
    API->>API: verify ECDSA signature over query before &signature=
    alt bad signature
        API-->>GGL: 403
    else signature valid
        API->>API: decode claim_token, check HMAC + age
        API->>DB: load user timezone, recent credited views
        API->>API: velocity checks (min watch, gap, rate)
        alt velocity flagged
            API->>DB: insert ad_reward_events status=rejected
            API-->>GGL: 200 rejected
        else ok
            API->>DB: record_verified_ad_reward(user, network, txn_id, unit, local_date, payload, nonce)
            DB->>DB: dedupe on (network, txn) + intent, lock balance, check cap 5
            DB-->>API: credited | verified (capped) | duplicate
            API-->>GGL: 200 credited / capped / duplicate
        end
    end
    App->>API: GET /v1/ads/credits (or refresh)
    API-->>App: credits, daily cap state, premium_until
```

---

## 7. Stripe webhook handler

### 7.1 Handler steps

1. Read the raw body (limit 512 KB). Do not parse it first.
2. `stripe-go` `webhook.ConstructEvent(payload, Stripe-Signature, STRIPE_WEBHOOK_SECRET)`.
   This checks the `t` timestamp (5-minute tolerance) and the `v1` HMAC-SHA256
   signature. Failure → 400, log `billing.webhook_bad_signature`, no DB write.
3. Switch on `event.Type` and map to user + subscription state (table below).
4. For events that only say "something changed", fetch the subscription from
   Stripe (`GET /v1/subscriptions/{id}`) instead of trusting partial data.
5. Call `sync_stripe_subscription(...)` as the database role with the event's
   `id` and `created` time. The database ignores events older than
   `last_event_at` and returns `stale = true`.
6. Respond 200. Log `billing.webhook_applied` with event id, type, user id,
   stale flag. No payload, no email, no card data.

Retries: Stripe resends on non-2xx. Every handler step is idempotent (upsert +
stale guard + unique `provider_sub_id`), so a retry or a duplicate delivery
cannot double-apply.

### 7.2 Event mapping

| Stripe event | Action |
|---|---|
| `checkout.session.completed` (mode=subscription) | user = `client_reference_id` (fallback: subscription metadata `user_id`). Retrieve subscription, sync with its status and period |
| `customer.subscription.created` | user = existing row by `provider_sub_id`, else subscription metadata `user_id`. Sync full object |
| `customer.subscription.updated` | Sync full object (status, period, `cancel_at_period_end`, `canceled_at`) |
| `customer.subscription.deleted` | Sync with status `canceled` |
| `invoice.paid`, `invoice.payment_failed` | Look up the subscription by invoice's subscription id, fetch it from Stripe, sync. Does not set status from the invoice |
| `customer.subscription.paused` / `.resumed` | Sync with status `paused` / object status |
| Any other event | 200, log and ignore |

Field notes: `current_period_start` / `current_period_end` come from the
subscription (in newer Stripe API versions they sit on the subscription items;
the mapper reads the top level first, then the first item). `plan_interval`
comes from the price's recurring interval (`month` / `year`). Unknown price ids
still sync with `price_id` stored and `plan_interval` null.

Client-reported payment state is never used: there is no endpoint that sets
premium or subscription fields. The only writers are this webhook, the
verified ad-reward path and `redeem_premium_credits()`.

### 7.3 Sequence

```mermaid
sequenceDiagram
    autonumber
    participant App
    participant API as Go API
    participant STR as Stripe
    participant DB as PostgreSQL

    App->>API: POST /v1/billing/checkout-session {plan:"month"} (Bearer)
    API->>STR: create Checkout Session (client_reference_id=uid, metadata.user_id=uid)
    STR-->>API: session.url
    API-->>App: {url}
    App->>STR: user pays on Checkout page
    STR->>API: POST /v1/webhooks/stripe (Stripe-Signature)
    API->>API: rate limit (webhook_ip), verify signature + timestamp
    alt bad signature
        API-->>STR: 400
    else valid
        API->>STR: GET subscription (full current state)
        STR-->>API: subscription object
        API->>DB: sync_stripe_subscription(user, sub_id, status, period, event id/time)
        DB->>DB: upsert by provider_sub_id, ignore if event older than last_event_at
        DB-->>API: row + stale flag
        API-->>STR: 200
    end
    App->>API: POST /v1/auth/refresh {refresh_token}
    API->>DB: rotate token, read premium_access_until (now sees subscription)
    API-->>App: new access JWT with premium=true, premium_until
    App->>API: GET /v1/subscription (Bearer)
    API->>DB: read subscriptions + premium_access_until
    API-->>App: status, current_period_end, premium.until
```

---

## 8. Auth sequence

```mermaid
sequenceDiagram
    autonumber
    participant App
    participant SB as Supabase Auth
    participant API as Go API
    participant DB as PostgreSQL

    App->>SB: sign in (password / OAuth / OTP) via Supabase SDK
    SB-->>App: Supabase access token (short proof of identity)
    App->>API: POST /v1/auth/session {supabase_access_token}
    API->>API: rate limits (auth_session_ip, auth_session_sub by sub hash)
    API->>SB: GET /.well-known/jwks.json (cached) -> verify JWT
    Note over API,SB: fallback GET /auth/v1/user if JWKS cannot verify
    API->>DB: upsert users(id=sub), provision streaks, premium_balance, 4 x user_stats
    API->>DB: read premium_access_until(sub)
    API->>DB: insert refresh_tokens (family_id, sha256(token), expires 30 d)
    API-->>App: access JWT (10 min, premium claim, lvl, rank) + refresh token
    Note over App,API: API calls use Authorization: Bearer access JWT

    App->>API: POST /v1/auth/refresh {refresh_token}
    API->>API: rate limit (auth_refresh_ip)
    API->>DB: BEGIN; SELECT row FOR UPDATE by sha256(token)
    alt token unknown / revoked / expired
        API-->>App: 401 invalid_refresh_token / refresh_expired
    else token already rotated  (reuse = theft signal)
        API->>DB: revoke all rows of family_id
        API-->>App: 401 refresh_reused
    else valid
        API->>DB: mark rotated_at, insert new token (same family), set replaced_by
        API->>DB: read premium_access_until(sub)
        API->>DB: COMMIT
        API-->>App: new access JWT + new refresh token
    end
```

XP engine sequence (session award):

```mermaid
sequenceDiagram
    participant App
    participant API as Go API
    participant DB as PostgreSQL
    App->>API: POST /v1/sessions (Bearer, client_session_id)
    API->>API: limits, JWT verify, validator
    API->>DB: BEGIN; advisory lock (user_id, local_date)
    API->>DB: load workout, user timezone, today's xp_events, repeat count
    API->>API: Stage 1 math: base, length, repeat, split, daily caps
    API->>DB: INSERT workout_sessions, xp_events (idempotency_key=session:<id>)
    API->>DB: UPDATE users.total_xp, user_stats.xp, streaks; milestones
    API->>DB: COMMIT
    API-->>App: 201 session + award breakdown
```

---

## 9. Logging and privacy

`log/slog` JSON handler to stdout. One line per request plus one line per
security/billing event.

Always present: `ts`, `level`, `msg`, `request_id`, `route` (pattern, not raw
path), `method`, `status`, `duration_ms`, `user_id` (UUID, or omitted),
`ip_hash` (HMAC-SHA256 of client IP with `IP_HASH_KEY`, 16 hex chars),
`error_code` (our code, not raw error text).

Never logged, at any level:

- `Authorization` header, access JWT, Supabase token, refresh token, claim
  token, `INTENT_HMAC_KEY`, `JWT_SIGNING_KEY`, Stripe keys, webhook secrets.
- Request/response bodies of `/v1/auth/*`, `/v1/ads/*`, `/v1/premium/*`,
  `/v1/billing/*`.
- Raw query string of the AdMob SSV callback (contains the signature). Only
  `transaction_id`, `key_id` and the outcome are logged.
- Stripe objects: no customer email, name, address, card, invoice amount or
  full payload. Event `id`, `type`, `created`, user id and the sync result only.
- Raw database errors (`err.Error()` from pgx can echo parameter values).
  Log `error_code` + SQLSTATE + query name; return a generic 500 body.

Implementation rules: handlers never pass `r` or headers to the logger; they
use an explicit `slog.Logger` built by middleware with allow-listed fields.
A `redact` helper strips sensitive keys if a map is ever logged. Access logs
use the chi route pattern so URLs with ids or tokens never reach the log.
Panic recovery logs the stack trace only (no headers, no body). Log sampling
is off for `warn` and above.

Security events (dedicated `event` field): `auth.session_issued`,
`auth.refresh_reuse`, `auth.logout`, `ads.ssv_bad_signature`,
`ads.ssv_rejected` (with `flags`), `ads.velocity_block`,
`billing.webhook_bad_signature`, `billing.webhook_applied`,
`billing.webhook_stale`, `rate_limit.blocked` (sampled 1 in 100).

---

## 10. Configuration (environment)

| Variable | Example | Notes |
|---|---|---|
| `APP_ENV` | `production` | |
| `HTTP_ADDR` | `:8080` | |
| `DATABASE_URL` | `postgres://ascend_api:...@db:5432/postgres` | Server only, never shipped in the app |
| `SUPABASE_URL` | `https://xxxx.supabase.co` | JWKS + `/auth/v1/user` |
| `SUPABASE_JWT_AUD` | `authenticated` | |
| `JWT_SIGNING_KEY` | Ed25519 private key (PEM, base64) | Rotatable via `kid`; public key at `/.well-known/jwks.json` |
| `JWT_ISSUER`, `JWT_AUDIENCE` | `https://api.ascend.app`, `ascend-app` | |
| `ACCESS_TTL` | `600s` | Requirement: 10 minutes |
| `REFRESH_TTL`, `REFRESH_FAMILY_MAX` | `720h`, `2160h` | 30 days sliding, 90 days max |
| `INTENT_HMAC_KEY` | 32+ random bytes | Signs ad claim tokens |
| `INTENT_TTL`, `AD_MAX_INTENT_AGE` | `300s`, `30m` | |
| `AD_UNIT_ID` | `rewarded_ascend` | Returned to the app |
| `AD_DAILY_CAP` | `5` | Must match migration 0007 |
| `AD_MIN_WATCH_SECONDS` | `15` | Velocity rule A |
| `VELOCITY_MIN_GAP`, `VELOCITY_MAX_PER_10MIN` | `20s`, `5` | Velocity rules B and C |
| `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET` | | Server only |
| `STRIPE_PRICE_MONTH`, `STRIPE_PRICE_YEAR` | `price_...` | Plan → price mapping |
| `STRIPE_PORTAL_RETURN_URL` | `ascend://billing` | |
| `REDIS_URL` | optional | Shared rate limiter |
| `TRUSTED_PROXY_CIDRS` | optional | For `X-Forwarded-For` |
| `IP_HASH_KEY` | 32+ random bytes | |
| `LOG_LEVEL` | `info` | |

Config is validated at startup; the service exits on missing or malformed
values. Health: `/healthz` returns 200 without DB access; `/readyz` pings the
pool and checks migration head.

---

## 11. Database changes added in this stage

| Migration | Change | Reason |
|---|---|---|
| `0006_refresh_tokens.sql` | New backend-only table `refresh_tokens` (hashed tokens, family id, rotation/revocation columns, indexes, RLS on, no client grants) | Rotating refresh tokens with reuse detection |
| `0007_ad_reward_hardening.sql` | Daily ad credit cap 10 → **5**; new `claim_intent_id` column + unique constraint on `ad_reward_events`; `record_verified_ad_reward()` replaced (new `p_claim_intent_id` parameter, cap 5, duplicate detection on network+transaction id **or** intent) | Stage 3 requirement: daily cap of 5 counted credits and one payout per claim intent |

Everything else from Stage 2 is used as-is: the generated level/rank columns,
`xp_events` idempotency and milestone indexes, `redeem_premium_credits()`,
`sync_stripe_subscription()`, `premium_access_until()`, `has_premium()`.

---

## 12. Assumptions and limits

- Supabase Postgres is reachable only from the backend; PostgREST / direct
  client access to `public` stays closed. The app talks only to this Go API.
- Single-region deployment is assumed. With several replicas, set `REDIS_URL`
  so IP and user buckets are shared.
- Session XP is computed on the server. Client-supplied rank or XP fields are
  rejected by validation (unknown field) or ignored (catalog rank wins).
- Quest completion is self-reported (a daily checklist item). Workout sessions
  are the verified activity for stat progression.
- AdMob keys endpoint: `https://www.gstatic.com/admob/reward/verifier-keys.json`.
  The exact query layout (`...&signature=...&key_id=...`) and the "sign
  everything before `&signature=`" rule follow AdMob SSV documentation; confirm
  against a live test callback before release, since Google can add query
  parameters.
