-- ============================================================================
-- Ascend · migration 0008 · app sync (onboarding answers + AI plan)
--
-- Adds:
--   * users.onboarding jsonb  : onboarding quiz answers (GET/PUT /v1/onboarding)
--   * public.user_plans       : latest generated plan per user (GET/POST /v1/plan)
--
-- The Go API writes these tables with the backend database role. The grants
-- below only allow an authenticated user to read and write their own rows
-- through PostgREST; no other user's row is visible (RLS).
-- ============================================================================

alter table public.users
  add column onboarding jsonb;

comment on column public.users.onboarding is
  'Onboarding quiz answers (goals, equipment, experience, injuries, injury_notes, saved_at). Validated by the Go API.';

-- Allow the authenticated user to update only their own onboarding column
-- through PostgREST (the Go API uses the backend role and bypasses this).
grant update (onboarding) on public.users to authenticated;

create table public.user_plans (
  user_id    uuid primary key references public.users (id) on delete cascade,
  plan       jsonb not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

comment on table public.user_plans is
  'Latest generated AI training plan per user (shape = Flutter PlanDraft).';

create trigger user_plans_set_updated_at
  before update on public.user_plans
  for each row execute function public.set_updated_at();

alter table public.user_plans enable row level security;

create policy user_plans_select_own
  on public.user_plans for select
  to authenticated
  using (user_id = (select auth.uid()));

create policy user_plans_insert_own
  on public.user_plans for insert
  to authenticated
  with check (user_id = (select auth.uid()));

create policy user_plans_update_own
  on public.user_plans for update
  to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

revoke all on public.user_plans from public, anon, authenticated;
grant select, insert, update on public.user_plans to authenticated;
grant all on public.user_plans to service_role;
