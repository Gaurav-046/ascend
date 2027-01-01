-- ============================================================================
-- Ascend · migration 0002 · core game tables
-- users, workouts, exercises, quests, user_quests, workout_sessions,
-- xp_events, user_stats, streaks
-- ============================================================================

-- ----------------------------------------------------------------------------
-- users: profile + cached overall XP. id equals the auth user id.
-- level and rank are generated from total_xp; the app never writes them.
-- ----------------------------------------------------------------------------
create table public.users (
  id            uuid primary key default gen_random_uuid(),
  username      text unique,
  display_name  text not null default 'Hunter',
  timezone      text not null default 'UTC',
  avatar_url    text,
  total_xp      bigint not null default 0 check (total_xp >= 0),
  level         smallint generated always as (public.level_from_xp(total_xp)) stored,
  rank          public.rank_tier generated always as (public.rank_from_level(public.level_from_xp(total_xp))) stored,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  constraint users_username_format
    check (username is null or username ~ '^[a-z0-9_]{3,24}$')
);

comment on column public.users.total_xp is
  'Running sum of xp_events.amount. Written only by the backend XP engine.';
comment on column public.users.level is
  'Generated from total_xp with the Ascend curve (levels 1..50).';
comment on column public.users.rank is
  'Generated from level: E 1-9, D 10-19, C 20-29, B 30-37, A 38-44, S 45-50.';

create trigger users_set_updated_at
  before update on public.users
  for each row execute function public.set_updated_at();

-- On Supabase, tie the profile row to the auth account.
-- pg_catalog is used (not information_schema) because it still shows auth.users
-- when the migration role has limited privileges on the auth schema.
do $do$
begin
  if exists (
    select 1
    from pg_catalog.pg_class c
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'auth' and c.relname = 'users' and c.relkind in ('r', 'p')
  ) then
    alter table public.users
      add constraint users_id_auth_fkey
      foreign key (id) references auth.users (id) on delete cascade;
  end if;
end
$do$;

-- ----------------------------------------------------------------------------
-- workouts: catalog. Official workouts have created_by = null.
-- ----------------------------------------------------------------------------
create table public.workouts (
  id              uuid primary key default gen_random_uuid(),
  slug            text not null unique,
  name            text not null,
  description     text,
  activity_type   public.activity_type not null,
  workout_rank    public.rank_tier not null default 'E',
  rank_multiplier numeric(3, 2) generated always as (
    case workout_rank
      when 'E' then 1.00
      when 'D' then 1.10
      when 'C' then 1.20
      when 'B' then 1.30
      when 'A' then 1.45
      when 'S' then 1.60
    end
  ) stored,
  estimated_minutes smallint not null check (estimated_minutes between 1 and 600),
  is_public       boolean not null default true,
  created_by      uuid references public.users (id) on delete set null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  constraint workouts_slug_format check (slug ~ '^[a-z0-9-]{2,64}$')
);

comment on column public.workouts.rank_multiplier is
  'R factor for the XP formula (docs/xp-system.md section 2).';

create index workouts_activity_type_idx on public.workouts (activity_type, workout_rank);
create index workouts_public_idx on public.workouts (workout_rank) where is_public;

create trigger workouts_set_updated_at
  before update on public.workouts
  for each row execute function public.set_updated_at();

-- ----------------------------------------------------------------------------
-- exercises: ordered exercise list of a workout.
-- ----------------------------------------------------------------------------
create table public.exercises (
  id             uuid primary key default gen_random_uuid(),
  workout_id     uuid not null references public.workouts (id) on delete cascade,
  position       smallint not null check (position > 0),
  name           text not null,
  instructions   text,
  target_metric  text not null default 'reps'
                 check (target_metric in ('reps', 'sets', 'seconds', 'meters', 'calories')),
  target_value   int check (target_value > 0),
  rest_seconds   int not null default 0 check (rest_seconds >= 0),
  created_at     timestamptz not null default now(),
  unique (workout_id, position)
);

-- ----------------------------------------------------------------------------
-- quests: catalog of quest templates (system daily quest, rest-day check-in,
-- weekly quests).
-- ----------------------------------------------------------------------------
create table public.quests (
  id              uuid primary key default gen_random_uuid(),
  code            text unique,
  title           text not null,
  description     text,
  scope           public.quest_scope not null default 'daily',
  activity_type   public.activity_type,
  xp_reward       int not null default 50 check (xp_reward >= 0),
  discipline_xp   int not null default 0 check (discipline_xp >= 0),
  is_active       boolean not null default true,
  created_at      timestamptz not null default now()
);

comment on column public.quests.code is
  'Fixed code for system quests, e.g. daily_quest, rest_day_checkin. Null for generated quests.';

-- ----------------------------------------------------------------------------
-- user_quests: quests assigned to a user for a date (weekly: week start date).
-- ----------------------------------------------------------------------------
create table public.user_quests (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references public.users (id) on delete cascade,
  quest_id      uuid not null references public.quests (id) on delete restrict,
  quest_date    date not null,
  status        public.user_quest_status not null default 'assigned',
  completed_at  timestamptz,
  xp_awarded    int not null default 0 check (xp_awarded >= 0),
  created_at    timestamptz not null default now(),
  unique (user_id, quest_id, quest_date),
  constraint user_quests_completed_consistency
    check ((status = 'completed') = (completed_at is not null))
);

create index user_quests_user_date_idx on public.user_quests (user_id, quest_date desc);
create index user_quests_quest_idx on public.user_quests (quest_id);

-- ----------------------------------------------------------------------------
-- workout_sessions: one logged training session.
--   activity_key : identity of the "identical activity" for the repeat penalty.
--                  For a library workout use 'workout:<workout_id>'. For a
--                  custom workout use 'custom:<stable-hash>'.
--   local_date   : the user's local date of performed_at. It drives both the
--                  repeat counter and the daily type caps.
--   xp_awarded / xp_breakdown are written by the backend XP engine only.
-- ----------------------------------------------------------------------------
create table public.workout_sessions (
  id                uuid primary key default gen_random_uuid(),
  user_id           uuid not null references public.users (id) on delete cascade,
  workout_id        uuid references public.workouts (id) on delete set null,
  activity_key      text not null,
  activity_type     public.activity_type not null,
  duration_minutes  smallint not null check (duration_minutes between 1 and 600),
  intensity         public.intensity_level not null default 'moderate',
  workout_rank      public.rank_tier not null default 'E',
  performed_at      timestamptz not null default now(),
  local_date        date not null,
  notes             text,
  xp_awarded        int not null default 0 check (xp_awarded >= 0),
  xp_breakdown      jsonb,
  created_at        timestamptz not null default now()
);

comment on column public.workout_sessions.xp_breakdown is
  'Engine output, e.g. {"base":225,"after_length":225,"repeat_index":1,"repeat_multiplier":1,"stats":{"strength":225},"capped":false}.';

create index workout_sessions_user_date_idx on public.workout_sessions (user_id, local_date, activity_type);
create index workout_sessions_user_performed_idx on public.workout_sessions (user_id, performed_at desc);
create index workout_sessions_repeat_idx on public.workout_sessions (user_id, local_date, activity_key);
create index workout_sessions_workout_idx on public.workout_sessions (workout_id) where workout_id is not null;

-- ----------------------------------------------------------------------------
-- xp_events: append-only XP ledger. One row per award.
--   amount       : overall XP
--   strength_xp + endurance_xp + agility_xp + discipline_xp <= amount
--                  (equal for workouts/quests; 0 for untagged milestones)
--   idempotency_key : caller-supplied unique key per logical award, e.g.
--                     'session:<uuid>', 'quest:<user_quest_id>',
--                     'milestone:<user_id>:streak_7'
-- ----------------------------------------------------------------------------
create table public.xp_events (
  id             bigint generated always as identity primary key,
  user_id        uuid not null references public.users (id) on delete cascade,
  source         public.xp_source not null,
  amount         int not null check (amount > 0),
  strength_xp    int not null default 0 check (strength_xp >= 0),
  endurance_xp   int not null default 0 check (endurance_xp >= 0),
  agility_xp     int not null default 0 check (agility_xp >= 0),
  discipline_xp  int not null default 0 check (discipline_xp >= 0),
  session_id     uuid references public.workout_sessions (id) on delete set null,
  quest_id       uuid references public.quests (id) on delete set null,
  milestone_code text,
  local_date     date not null,
  idempotency_key text not null unique,
  created_at     timestamptz not null default now(),
  constraint xp_events_stat_sum
    check (strength_xp + endurance_xp + agility_xp + discipline_xp <= amount),
  constraint xp_events_milestone_has_code
    check ((source = 'milestone') = (milestone_code is not null))
);

comment on table public.xp_events is
  'Append-only XP ledger. Updates and deletes are not granted to any client role.';

-- High-frequency indexes for xp_events.
create index xp_events_user_created_idx on public.xp_events (user_id, created_at desc);
create index xp_events_user_day_source_idx on public.xp_events (user_id, local_date, source);
create index xp_events_session_idx on public.xp_events (session_id) where session_id is not null;
create index xp_events_quest_idx on public.xp_events (quest_id) where quest_id is not null;
-- A milestone pays once per user. The database rejects a second award.
create unique index xp_events_one_milestone_idx
  on public.xp_events (user_id, milestone_code)
  where milestone_code is not null;

-- ----------------------------------------------------------------------------
-- user_stats: one XP pool per stat. level and rank are generated.
-- ----------------------------------------------------------------------------
create table public.user_stats (
  user_id     uuid not null references public.users (id) on delete cascade,
  stat        public.stat_kind not null,
  xp          bigint not null default 0 check (xp >= 0),
  level       smallint generated always as (public.level_from_xp(xp)) stored,
  rank        public.rank_tier generated always as (public.rank_from_level(public.level_from_xp(xp))) stored,
  updated_at  timestamptz not null default now(),
  primary key (user_id, stat)
);

create trigger user_stats_set_updated_at
  before update on public.user_stats
  for each row execute function public.set_updated_at();

-- ----------------------------------------------------------------------------
-- streaks: one row per user.
-- ----------------------------------------------------------------------------
create table public.streaks (
  user_id           uuid primary key references public.users (id) on delete cascade,
  current_days      int not null default 0 check (current_days >= 0),
  longest_days      int not null default 0 check (longest_days >= 0),
  last_active_date  date,
  updated_at        timestamptz not null default now(),
  constraint streaks_longest_ge_current check (longest_days >= current_days)
);

create trigger streaks_set_updated_at
  before update on public.streaks
  for each row execute function public.set_updated_at();
