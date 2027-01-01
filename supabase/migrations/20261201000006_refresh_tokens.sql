-- ============================================================================
-- Ascend · migration 0006 · refresh tokens (Go backend sessions)
--
-- Opaque rotating refresh tokens live here. Only the SHA-256 hash of a token
-- is stored, so a database leak does not expose usable tokens.
-- No client role can read this table: it is backend-only.
-- ============================================================================

create table public.refresh_tokens (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid not null references public.users (id) on delete cascade,
  family_id       uuid not null,                     -- one login = one family
  token_hash      text not null unique
                  check (token_hash ~ '^[0-9a-f]{64}$'),
  issued_at       timestamptz not null default now(),
  expires_at      timestamptz not null,
  rotated_at      timestamptz,                       -- set when this token was used
  revoked_at      timestamptz,                       -- logout, reuse detection, admin action
  replaced_by     uuid references public.refresh_tokens (id) on delete set null,
  user_agent_hash text,
  ip_hash         text,
  constraint refresh_tokens_expiry_after_issue check (expires_at > issued_at),
  constraint refresh_tokens_rotation_consistency
    check (rotated_at is null or replaced_by is not null)
);

comment on table public.refresh_tokens is
  'Backend-only. One row per issued refresh token. Reuse of a rotated token revokes the whole family.';

create index refresh_tokens_user_idx on public.refresh_tokens (user_id);
create index refresh_tokens_family_idx on public.refresh_tokens (family_id);
create index refresh_tokens_live_expiry_idx
  on public.refresh_tokens (expires_at)
  where revoked_at is null;

alter table public.refresh_tokens enable row level security;

revoke all on public.refresh_tokens from anon, authenticated;
grant all on public.refresh_tokens to service_role;
