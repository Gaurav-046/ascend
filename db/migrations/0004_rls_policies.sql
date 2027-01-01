-- ============================================================================
-- Ascend · migration 0004 · row-level security and privileges
--
-- Model:
--   authenticated : reads and writes only its own rows (auth.uid()).
--   anon          : no table access at all.
--   service_role  : backend only (XP engine, ad SSV, Stripe webhook). Bypasses
--                   RLS and owns full table and function privileges.
--
-- Tables that hold reward state (xp_events, user_stats, streaks,
-- user_quests, ad_reward_events, premium_balance, subscriptions) are READ-ONLY
-- for clients. Clients change them only through backend code or through the
-- SECURITY DEFINER functions in migration 0005.
--
-- Note: RLS is ENABLED but not FORCED. The table owner (postgres) must keep
-- the ability to bypass RLS so that the SECURITY DEFINER functions work.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Enable RLS on every table in public.
-- ----------------------------------------------------------------------------
alter table public.users               enable row level security;
alter table public.workouts            enable row level security;
alter table public.exercises           enable row level security;
alter table public.quests              enable row level security;
alter table public.user_quests         enable row level security;
alter table public.workout_sessions    enable row level security;
alter table public.xp_events           enable row level security;
alter table public.user_stats          enable row level security;
alter table public.streaks             enable row level security;
alter table public.ad_reward_events    enable row level security;
alter table public.premium_balance     enable row level security;
alter table public.subscriptions       enable row level security;

-- ----------------------------------------------------------------------------
-- 2. Policies: owner access (users and user-scoped tables)
--    (select auth.uid()) lets the planner evaluate auth.uid() once per query.
-- ----------------------------------------------------------------------------
-- users: read, create and edit own profile. total_xp, level and rank are not
-- updatable by clients (see column grants in section 3).
create policy users_select_own on public.users
  for select to authenticated
  using (id = (select auth.uid()));

create policy users_insert_own on public.users
  for insert to authenticated
  with check (id = (select auth.uid()));

create policy users_update_own on public.users
  for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

-- workout_sessions: read, log, and edit notes on own sessions.
-- Delete is not allowed for clients, so a session cannot be re-logged to farm
-- XP on the same day.
create policy workout_sessions_select_own on public.workout_sessions
  for select to authenticated
  using (user_id = (select auth.uid()));

create policy workout_sessions_insert_own on public.workout_sessions
  for insert to authenticated
  with check (user_id = (select auth.uid()));

create policy workout_sessions_update_own on public.workout_sessions
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

-- XP ledger: read own history only. No client writes.
create policy xp_events_select_own on public.xp_events
  for select to authenticated
  using (user_id = (select auth.uid()));

-- Stats: read own pools only. No client writes.
create policy user_stats_select_own on public.user_stats
  for select to authenticated
  using (user_id = (select auth.uid()));

-- Streaks: read own row only. No client writes.
create policy streaks_select_own on public.streaks
  for select to authenticated
  using (user_id = (select auth.uid()));

-- Quests assigned to the user: read own only. Status changes go through the
-- backend, which verifies completion and writes the XP.
create policy user_quests_select_own on public.user_quests
  for select to authenticated
  using (user_id = (select auth.uid()));

-- Ad reward log: read own history only. Writes only from the SSV backend.
create policy ad_reward_events_select_own on public.ad_reward_events
  for select to authenticated
  using (user_id = (select auth.uid()));

-- Premium balance: read own balance only. Credits and premium_until change
-- only inside record_verified_ad_reward() and redeem_premium_credits().
create policy premium_balance_select_own on public.premium_balance
   for select to authenticated
  using (user_id = (select auth.uid()));

-- Subscriptions: read own rows only. Writes only from the Stripe webhook.
create policy subscriptions_select_own on public.subscriptions
  for select to authenticated
  using (user_id = (select auth.uid()));

-- ----------------------------------------------------------------------------
-- 3. Policies: catalog read access
-- ----------------------------------------------------------------------------
create policy workouts_select_catalog on public.workouts
  for select to authenticated
  using (is_public);

create policy exercises_select_catalog on public.exercises
  for select to authenticated
  using (
    exists (
      select 1 from public.workouts w
      where w.id = exercises.workout_id and w.is_public
    )
  );

create policy quests_select_catalog on public.quests
  for select to authenticated
  using (is_active);

-- ----------------------------------------------------------------------------
-- 4. Privileges
-- ----------------------------------------------------------------------------
-- Remove the default public-schema grants, then grant the minimum.
revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;

-- Backend role: full access (RLS bypass follows from its BYPASSRLS attribute).
grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;
grant usage on schema public to service_role;

-- authenticated: profile
grant select on public.users to authenticated;
grant insert (id, username, display_name, timezone, avatar_url)
  on public.users to authenticated;
grant update (username, display_name, timezone, avatar_url)
  on public.users to authenticated;

-- authenticated: catalogs (read only)
grant select on public.workouts, public.exercises, public.quests to authenticated;

-- authenticated: own sessions (raw fields only; XP fields stay server-side)
grant select on public.workout_sessions to authenticated;
grant insert (id, user_id, workout_id, activity_key, activity_type, duration_minutes,
              intensity, workout_rank, performed_at, local_date, notes)
  on public.workout_sessions to authenticated;
grant update (notes) on public.workout_sessions to authenticated;

-- authenticated: own reward state (read only)
grant select on public.xp_events,
                public.user_stats,
                public.streaks,
                public.user_quests,
                public.ad_reward_events,
                public.premium_balance,
                public.subscriptions
  to authenticated;

-- Trigger functions are never called by clients.
revoke all on function public.set_updated_at() from public, anon, authenticated;

-- Future tables in public follow the same closed default: no grants to anon
-- or authenticated unless a migration adds them.
-- Supabase sets its own default privileges for the postgres role (grant all to
-- anon, authenticated, service_role). This revoke runs as the same role and
-- overrides them, so new tables and functions start closed.
alter default privileges in schema public
  revoke all on tables from anon, authenticated;
alter default privileges in schema public
  revoke all on sequences from anon, authenticated;
alter default privileges in schema public
  revoke all on functions from public, anon, authenticated;
alter default privileges in schema public
  grant all on tables to service_role;
alter default privileges in schema public
  grant all on sequences to service_role;
alter default privileges in schema public
  grant execute on functions to service_role;
