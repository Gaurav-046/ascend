-- ============================================================================
-- Ascend · migration 0001 · foundation
-- Roles, enum types, XP curve helpers, updated_at trigger.
-- Target: PostgreSQL 15+ (Supabase compatible). Plain PostgreSQL works too.
--
-- No extension is required: gen_random_uuid() is built into PostgreSQL 13+ and
-- pgcrypto is already installed in the "extensions" schema on Supabase, so the
-- migration does not need CREATE EXTENSION rights on a hosted project.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- Roles. Supabase already has these. Create them on a plain PostgreSQL server.
--   anon / authenticated : client roles, subject to RLS
--   service_role         : backend role, bypasses RLS (Stripe webhook, ad SSV,
--                          XP engine)
-- ----------------------------------------------------------------------------
do $do$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    create role service_role nologin noinherit bypassrls;
  end if;
end
$do$;

-- ----------------------------------------------------------------------------
-- auth.uid(). Exists on Supabase. On plain PostgreSQL a small shim is created
-- that reads the same GUC a JWT-aware gateway (PostgREST) sets.
-- ----------------------------------------------------------------------------
do $do$
begin
  if not exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'auth' and p.proname = 'uid'
  ) then
    execute 'create schema if not exists auth';
    execute $fn$
      create function auth.uid() returns uuid
      language sql stable
      as $body$
        select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
      $body$
    $fn$;
    -- Plain PostgreSQL only: let the client roles call the shim.
    -- (Supabase already sets these grants on its own auth schema.)
    execute 'grant usage on schema auth to anon, authenticated, service_role';
    execute 'grant execute on function auth.uid() to anon, authenticated, service_role';
  end if;
end
$do$;

-- ----------------------------------------------------------------------------
-- Enum types
-- ----------------------------------------------------------------------------
create type public.rank_tier as enum ('E', 'D', 'C', 'B', 'A', 'S');

create type public.activity_type as enum (
  'strength',   -- weights, calisthenics
  'endurance',  -- run, cycle, swim, row
  'agility',    -- sprint drills, jump rope, balance, plyometrics
  'circuit',    -- hybrid: Strength 0.6 + Endurance 0.4
  'hiit',       -- hybrid: Endurance 0.5 + Agility 0.5
  'sprint',     -- hybrid: Agility 0.6 + Endurance 0.4
  'mobility',   -- hybrid: Agility 0.6 + Discipline 0.4
  'discipline'  -- daily quest, rest-day check-in
);

create type public.intensity_level as enum ('light', 'moderate', 'hard', 'max');

create type public.stat_kind as enum ('strength', 'endurance', 'agility', 'discipline');

create type public.xp_source as enum ('workout', 'quest', 'checkin', 'milestone');

create type public.quest_scope as enum ('daily', 'weekly');

create type public.user_quest_status as enum ('assigned', 'completed', 'expired', 'skipped');

create type public.ad_event_status as enum ('verified', 'credited', 'rejected');

create type public.subscription_status as enum (
  'active', 'trialing', 'past_due', 'canceled',
  'unpaid', 'incomplete', 'incomplete_expired', 'paused'
);

-- ----------------------------------------------------------------------------
-- XP curve helpers. These implement docs/xp-system.md section 4.3 exactly.
--
--   C(n) = round_to_5(150 + 1850 * (1 - exp(-(n - 1) / 15)))
--
-- level_from_xp() and rank_from_level() are IMMUTABLE so generated columns can
-- use them.
-- ----------------------------------------------------------------------------
create or replace function public.xp_cost(p_level int)
returns int
language sql
immutable
strict
set search_path = ''
as $fn$
  select (
    round((150 + 1850 * (1 - exp(-(p_level - 1)::double precision / 15))) / 5) * 5
  )::int;
$fn$;

comment on function public.xp_cost(int) is
  'XP needed to go from level p_level to p_level + 1 (Ascend curve v1.0).';

create or replace function public.level_from_xp(p_xp bigint)
returns smallint
language plpgsql
immutable
strict
set search_path = ''
as $fn$
declare
  v_total bigint := 0;
  v_n int;
begin
  if p_xp <= 0 then
    return 1::smallint;
  end if;

  for v_n in 1..50 loop
    if p_xp < v_total + public.xp_cost(v_n) then
      return v_n::smallint;
    end if;
    v_total := v_total + public.xp_cost(v_n);
  end loop;

  return 50::smallint;  -- level cap
end;
$fn$;

comment on function public.level_from_xp(bigint) is
  'Overall or stat level (1..50) for a total XP amount.';

create or replace function public.rank_from_level(p_level int)
returns public.rank_tier
language sql
immutable
strict
set search_path = ''
as $fn$
  select (case
    when p_level >= 45 then 'S'
    when p_level >= 38 then 'A'
    when p_level >= 30 then 'B'
    when p_level >= 20 then 'C'
    when p_level >= 10 then 'D'
    else 'E'
  end)::public.rank_tier;
$fn$;

comment on function public.rank_from_level(int) is
  'Rank tier for an overall level: E 1-9, D 10-19, C 20-29, B 30-37, A 38-44, S 45-50.';

-- ----------------------------------------------------------------------------
-- updated_at trigger
-- ----------------------------------------------------------------------------
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $fn$
begin
  new.updated_at := now();
  return new;
end;
$fn$;
