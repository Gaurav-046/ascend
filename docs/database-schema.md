# Ascend — Database Schema (PostgreSQL)

Implements the XP system in `docs/xp-system.md` on PostgreSQL 15+ (tested on 18.6).
Works on Supabase as-is. On plain PostgreSQL a small `auth.uid()` shim is created.

Migrations, in order:

| File | Contents |
|---|---|
The `db/migrations/` files are the source. The same SQL is copied to `supabase/migrations/` with timestamped names (`20261201000001_foundation.sql` … `20261201000007_ad_reward_hardening.sql`). Supabase applies the `supabase/migrations/` copy. Keep both in sync when you edit SQL.

| `db/migrations/0001_foundation.sql` | Roles, enum types, `xp_cost()`, `level_from_xp()`, `rank_from_level()`, `set_updated_at()` |
| `db/migrations/0002_core_tables.sql` | `users`, `workouts`, `exercises`, `quests`, `user_quests`, `workout_sessions`, `xp_events`, `user_stats`, `streaks` |
| `db/migrations/0003_rewards_billing.sql` | `ad_reward_events`, `premium_balance`, `subscriptions` |
| `db/migrations/0004_rls_policies.sql` | RLS on every table, policies, table privileges |
| `db/migrations/0005_reward_billing_functions.sql` | `redeem_premium_credits()`, `record_verified_ad_reward()`, `sync_stripe_subscription()`, `premium_access_until()`, `my_premium_until()`, `has_premium()` |
| `db/migrations/0006_refresh_tokens.sql` | `refresh_tokens` (backend-only session table for rotating refresh tokens) |
| `db/migrations/0007_ad_reward_hardening.sql` | Ad credit daily cap 10 → 5, `ad_reward_events.claim_intent_id` (one intent pays once), updated `record_verified_ad_reward()` |

Test: `db/tests/smoke_test.sql` runs on a fresh scratch database after all
migrations and ends with `ALL TESTS PASSED`.

---

## 1. ERD

```mermaid
erDiagram
    users ||--o{ workout_sessions : "logs"
    users ||--o{ xp_events : "earns"
    users ||--|{ user_stats : "has 4 (STR/END/AGI/DISC)"
    users ||--|| streaks : "has"
    users ||--o{ user_quests : "is assigned"
    users ||--o{ ad_reward_events : "watches"
    users ||--|| premium_balance : "has"
    users ||--o{ subscriptions : "has"

    workouts ||--o{ exercises : "contains"
    workouts ||--o{ workout_sessions : "is performed as"
    quests   ||--o{ user_quests : "is assigned as"
    quests   ||--o{ xp_events : "rewards"
    workout_sessions ||--o{ xp_events : "produces"
```

### Relationships in words

- **users** — 1:1 with the auth account. `id` = auth user id. Stores
  `total_xp`; `level` and `rank` are generated columns from `total_xp`.
- **users → workout_sessions** (1:N) — every logged session belongs to one user.
  `workout_id` is optional (custom workouts), so the catalog can change without
  breaking history.
- **workouts → exercises** (1:N) — ordered exercise list; `position` is unique
  inside a workout.
- **workouts → workout_sessions** (1:N, optional) — a session can reference a
  library workout.
- **workout_sessions → xp_events** (1:N, optional) — the XP awards produced by
  a session. In practice one award per session, enforced by the unique
  `idempotency_key` (`session:<id>`).
- **quests → user_quests** (1:N) — quest templates. A user gets one
  `user_quests` row per quest per `quest_date`.
- **quests → xp_events** (1:N, optional) — the quest reward award.
- **users → xp_events** (1:N) — the append-only XP ledger. One row per award:
  overall XP plus the per-stat shares.
- **users → user_stats** (1:N, always 4) — one row per stat (`strength`,
  `endurance`, `agility`, `discipline`). `level` and `rank` are generated from
  `xp`.
- **users → streaks** (1:0..1) — current and longest streak.
- **users → ad_reward_events** (1:N) — one row per verified rewarded-ad view.
- **users → premium_balance** (1:0..1) — unredeemed credits and `premium_until`.
- **users → subscriptions** (1:N) — Stripe subscription mirror, keyed by
  `provider_sub_id`.

### Table details

**users**

| Column | Type | Notes |
|---|---|---|
| id | uuid PK | = auth user id |
| username | text unique | `^[a-z0-9_]{3,24}$` |
| display_name | text | default `Hunter` |
| timezone | text | IANA name, default `UTC`. Defines the local day for caps |
| avatar_url | text | |
| total_xp | bigint ≥ 0 | sum of `xp_events.amount` |
| level | smallint generated | `level_from_xp(total_xp)`, 1–50 |
| rank | rank_tier generated | `rank_from_level(level)`, E–S |
| created_at, updated_at | timestamptz | `updated_at` by trigger |

**workouts** — `slug` unique, `activity_type`, `workout_rank` (E–S),
generated `rank_multiplier` (1.00 / 1.10 / 1.20 / 1.30 / 1.45 / 1.60),
`estimated_minutes`, `is_public`, `created_by` (null = official).

**exercises** — `workout_id` FK cascade, `position`, `name`, `instructions`,
`target_metric` (`reps`, `sets`, `seconds`, `meters`, `calories`), `target_value`,
`rest_seconds`. Unique `(workout_id, position)`.

**quests** — `code` (unique, for fixed system quests: `daily_quest`,
`rest_day_checkin`), `scope` (`daily`, `weekly`), `activity_type`, `xp_reward`,
`discipline_xp`, `is_active`.

**user_quests** — `user_id`, `quest_id`, `quest_date`, `status`
(`assigned`, `completed`, `expired`, `skipped`), `completed_at`, `xp_awarded`.
Unique `(user_id, quest_id, quest_date)`. CHECK: `completed` ⇔ `completed_at`
is set.

**workout_sessions**

| Column | Notes |
|---|---|
| user_id | FK cascade |
| workout_id | nullable FK (set null on delete) |
| activity_key | identity of the "identical activity" for the repeat penalty: `workout:<id>` or `custom:<hash>` |
| activity_type | enum: strength, endurance, agility, circuit, hiit, sprint, mobility, discipline |
| duration_minutes | 1–600 |
| intensity | light / moderate / hard / max |
| workout_rank | E–S, copied from the workout for history |
| performed_at, local_date | `local_date` = user-local day; drives repeat counter and daily caps |
| xp_awarded, xp_breakdown | written by the backend XP engine only |

**xp_events** (append-only ledger)

| Column | Notes |
|---|---|
| id | bigint identity PK |
| user_id | FK cascade |
| source | `workout`, `quest`, `checkin`, `milestone` |
| amount | overall XP, > 0 |
| strength_xp, endurance_xp, agility_xp, discipline_xp | stat shares, each ≥ 0, sum ≤ amount |
| session_id, quest_id | optional links |
| milestone_code | set exactly when `source = 'milestone'` |
| local_date | user-local day of the award |
| idempotency_key | unique; one logical award can never be recorded twice |
| created_at | timestamptz |

Unique partial index on `(user_id, milestone_code)` → a milestone pays once.

**user_stats** — PK `(user_id, stat)`. `xp` bigint; generated `level`, `rank`.

**streaks** — PK `user_id`. `current_days`, `longest_days`,
`last_active_date`; CHECK `longest_days ≥ current_days`.

**ad_reward_events**

| Column | Notes |
|---|---|
| id | bigint identity PK |
| user_id | FK cascade |
| network | `admob`, `applovin`, `unity`, `ironsource` |
| provider_txn_id | transaction id from the ad network |
| ad_unit | optional |
| status | `verified` (logged, no credit), `credited` (+1 credit), `rejected` |
| credits_awarded | 0 or 1 |
| claim_intent_id | uuid from the server-issued claim intent; unique when set, so one intent pays once |
| local_date | user-local day of the view; used for the daily ad cap |
| verified_at, credited_at, raw_payload | audit data |
| created_at | timestamptz |

Unique `(network, provider_txn_id)` → replay of the same ad view is a no-op.
Unique `claim_intent_id` → a claim intent cannot pay on two transaction ids.

**premium_balance**

| Column | Notes |
|---|---|
| user_id | PK, FK cascade |
| credits | unredeemed credits, ≥ 0 |
| lifetime_credits | total credits ever earned |
| lifetime_redeemed | total credits ever spent |
| premium_until | paid-until time from ad credits |
| updated_at | trigger |

CHECK: `lifetime_credits ≥ credits + lifetime_redeemed`.

**subscriptions**

| Column | Notes |
|---|---|
| id | uuid PK |
| user_id | FK cascade |
| provider | `stripe` |
| provider_sub_id | Stripe `sub_...`, unique — upsert key |
| provider_customer_id, price_id | Stripe references |
| plan_interval | `month` or `year` |
| status | active, trialing, past_due, canceled, unpaid, incomplete, incomplete_expired, paused |
| current_period_start, current_period_end | from the Stripe subscription object |
| cancel_at_period_end, canceled_at | |
| last_event_id, last_event_at | Stripe event id and created time; older events are ignored |
| created_at, updated_at | |

---

## 2. Indexes

High-frequency tables:

**xp_events**

| Index | Purpose |
|---|---|
| `xp_events_user_created_idx (user_id, created_at desc)` | XP history feed |
| `xp_events_user_day_source_idx (user_id, local_date, source)` | Daily sums and caps |
| `xp_events_idempotency_key_key (idempotency_key)` | Duplicate-award guard |
| `xp_events_one_milestone_idx (user_id, milestone_code) where milestone_code is not null` | Milestone pays once |
| `xp_events_session_idx (session_id) where session_id is not null` | Session → awards lookup |
| `xp_events_quest_idx (quest_id) where quest_id is not null` | Quest → award lookup |

**ad_reward_events**

| Index | Purpose |
|---|---|
| `ad_reward_events_user_created_idx (user_id, created_at desc)` | Ad history |
| `ad_reward_events_user_day_credited_idx (user_id, local_date) where status = 'credited'` | Daily ad credit cap count |
| `ad_reward_events_network_provider_txn_id_key (network, provider_txn_id)` | Replay guard |
| `ad_reward_events_claim_intent_key (claim_intent_id)` | One payout per claim intent |
| `ad_reward_events_network_created_idx (network, created_at desc)` | Network reconciliation |

Other indexes: sessions `(user_id, local_date, activity_type)`,
`(user_id, performed_at desc)`, `(user_id, local_date, activity_key)`;
user_stats PK; user_quests `(user_id, quest_date desc)`; subscriptions
`(user_id)` and partial `(user_id, current_period_end desc)` for live statuses.

---

## 3. Row-level security

RLS is enabled on every table. **Not** forced: the table owner keeps bypass so
the SECURITY DEFINER functions work. Policies target `authenticated`; `anon`
has no table grants at all.

| Table | authenticated | service_role |
|---|---|---|
| users | select, insert, update **own** row. Only `username, display_name, timezone, avatar_url` are writable; `total_xp`, `level`, `rank` are not | all |
| workouts, exercises, quests | select catalog only (`is_public` / `is_active`) | all |
| workout_sessions | select, insert own raw session fields; update `notes` only; **no delete** | all |
| xp_events | select own | all |
| user_stats | select own | all |
| streaks | select own | all |
| user_quests | select own | all |
| ad_reward_events | select own | all |
| premium_balance | select own | all |
| subscriptions | select own | all |
| refresh_tokens | no access | all |

All owner policies use `user_id = (select auth.uid())` (or `id` for `users`).
Default privileges revoke table and sequence access from `anon` and
`authenticated`, so a new table is closed until a migration opens it.

Client-callable RPCs (SECURITY DEFINER):

| Function | Who can call | What it does |
|---|---|---|
| `redeem_premium_credits()` | authenticated | Spends 8 own credits for +7 days |
| `my_premium_until()` | authenticated | Own premium end time |
| `has_premium()` | authenticated | Own premium status (for future premium-only tables) |

Backend-only RPCs: `record_verified_ad_reward()`,
`sync_stripe_subscription()`, `premium_access_until(uuid)` — execute granted to
`service_role` only.

---

## 4. Reward-stacking model

### Earn: one verified ad view = 1 credit

The ad network server sends a server-side verification callback. The backend
calls, as `service_role`:

```sql
select public.record_verified_ad_reward(
  p_user            => '<user uuid>',
  p_network         => 'admob',
  p_provider_txn_id => 'txn-123',
  p_ad_unit         => 'rewarded_main',
  p_local_date      => '2027-01-01',      -- user's local date, optional
  p_raw_payload     => '{"intent_age_ms":18230}'::jsonb,   -- sanitized audit data only
  p_claim_intent_id => '<nonce uuid>'      -- from the server-issued claim intent
);
```

Steps inside one transaction:

1. Insert the event as `verified`. If `(network, provider_txn_id)` already
   exists, or this `claim_intent_id` was already used, return the first
   outcome with `duplicate = true`. No new credit.
2. Lock the user's `premium_balance` row (`for update`).
3. Count `credited` events for `(user_id, local_date)`. Cap = **5** (migration 0007).
4. Under the cap: event → `credited`, `credits_awarded = 1`; balance
   `credits += 1`, `lifetime_credits += 1`.
   At the cap: the event stays `verified` with 0 credits. It is logged but pays
   nothing.

Returns `{event_id, status, credited, duplicate, credits_awarded, balance}`.

### Redeem: 8 credits = +7 days, stacking

```sql
-- from the app, as the signed-in user
select * from public.redeem_premium_credits();
-- -> credits (new balance), premium_until (new end time)
```

```
base          = greatest(coalesce(premium_until, now()), now())
premium_until = base + interval '7 days'
credits      -= 8
```

- If no premium is active, the 7 days start now.
- If premium runs into the future, the 7 days are added to the end. Example:
  premium until Feb 1 → redeem → premium until Feb 8. A second redeem on the
  same day → Feb 15.
- The row is locked `for update`, so two parallel calls cannot spend the same
  credits. Fewer than 8 credits raises `P0001` and changes nothing.

### Effective premium access

```
premium_access_until(user) =
  max(premium_balance.premium_until,
      max(subscriptions.current_period_end where status in ('active','trialing','past_due')))
```

`-infinity` when the user has neither. Ad credits and Stripe subscriptions are
independent and both count. `has_premium()` checks `my_premium_until() > now()`.

---

## 5. Stripe sync

The webhook handler (edge function or backend) verifies the Stripe signature,
maps the Stripe customer to the user, then calls as `service_role`:

```sql
select public.sync_stripe_subscription(
  p_user                 => '<user uuid>',
  p_provider_sub_id      => 'sub_123',
  p_status               => 'active',
  p_provider_customer_id => 'cus_123',
  p_price_id             => 'price_monthly',
  p_plan_interval        => 'month',
  p_current_period_start => '2027-01-01T00:00:00Z',
  p_current_period_end   => '2027-02-01T00:00:00Z',
  p_cancel_at_period_end => false,
  p_canceled_at          => null,
  p_event_id             => 'evt_123',
  p_event_created        => '2027-01-01T00:00:05Z'
);
```

- Upsert key: `provider_sub_id`.
- **Out-of-order guard:** if the stored `last_event_at` is newer than the
  incoming event time, the update is skipped and the call returns
  `stale = true` with the current row. A late `past_due` event cannot roll back
  an `active` state.
- Status mapping: use the Subscription object status
  (`active`, `trialing`, `past_due`, `canceled`, `unpaid`, `incomplete`,
  `incomplete_expired`, `paused`). For `customer.subscription.deleted`, send
  `canceled`.
- Access uses `current_period_end` for live statuses only. A canceled
  subscription keeps access until the stored period end while status is
  live; after `canceled` the period end is ignored.

---

## 6. How the XP engine uses this schema (Stage 3)

1. Validate the session, compute XP with the Stage 1 rules, write
   `workout_sessions.xp_awarded` and `xp_breakdown`.
2. In the same transaction, insert the `xp_events` row(s) with
   `idempotency_key = 'session:<session_id>'`, update `users.total_xp`,
   `user_stats.xp` (per stat), `user_quests`, `streaks`, and insert milestone
   events with `milestone_code`.
3. Daily type caps and repeat counts are derived from `xp_events`
   (`user_id, local_date`) and `workout_sessions` (`user_id, local_date,
   activity_key`). Both have indexes for these lookups.
4. Run this as `service_role`. Clients never write XP values.

Level and rank are never written by hand: `users` and `user_stats` compute them
in generated columns with the exact Stage 1 curve. Spot checks from the test:
`5060 XP → level 10, rank D`; `150 XP → level 2`; `70425 XP → level 50`.

---

## 7. Running the migrations

```bash
# Supabase: the same files are copied to supabase/migrations/ with timestamped
# names (20261201000001_... to 20261201000007_...). Push to main and the
# Supabase GitHub integration applies them. Local CLI: `supabase db push`.
# Plain PostgreSQL:
for f in db/migrations/000*.sql; do psql -v ON_ERROR_STOP=1 -d ascend -f "$f"; done

# Smoke test on a fresh scratch database:
psql -v ON_ERROR_STOP=1 -d ascend_test -f db/tests/smoke_test.sql
```
