-- ============================================================================
-- Ascend · migration 0003 · rewards and billing
-- ad_reward_events, premium_balance, subscriptions
-- ============================================================================

-- ----------------------------------------------------------------------------
-- ad_reward_events: one row per verified ad view (rewarded ad SSV callback).
--   unique (network, provider_txn_id) makes replay of the same ad view safe.
--   status:
--     'verified' : the ad network verified the view, no credit given
--                  (for example the daily ad credit cap is reached)
--     'credited' : 1 credit was added to premium_balance
--     'rejected' : invalid callback (bad signature, unknown user, fraud check)
-- ----------------------------------------------------------------------------
create table public.ad_reward_events (
  id               bigint generated always as identity primary key,
  user_id          uuid not null references public.users (id) on delete cascade,
  network          text not null check (network in ('admob', 'applovin', 'unity', 'ironsource')),
  provider_txn_id  text not null,
  ad_unit          text,
  status           public.ad_event_status not null default 'verified',
  credits_awarded  smallint not null default 0 check (credits_awarded between 0 and 1),
  local_date       date not null,
  verified_at      timestamptz,
  credited_at      timestamptz,
  raw_payload      jsonb,
  created_at       timestamptz not null default now(),
  unique (network, provider_txn_id),
  constraint ad_reward_events_credited_consistency
    check ((status = 'credited') = (credits_awarded = 1 and credited_at is not null))
);

comment on table public.ad_reward_events is
  'Append-only log of verified rewarded-ad views. Daily credit cap: 5 per user per local_date (set by migration 0007).';

-- High-frequency indexes for ad_reward_events.
create index ad_reward_events_user_created_idx on public.ad_reward_events (user_id, created_at desc);
create index ad_reward_events_user_day_credited_idx
  on public.ad_reward_events (user_id, local_date)
  where status = 'credited';
create index ad_reward_events_network_created_idx on public.ad_reward_events (network, created_at desc);

-- ----------------------------------------------------------------------------
-- premium_balance: unredeemed ad credits and the paid-until timestamp.
--   Conversion: 8 credits = +7 days of premium.
--   premium_until stacks on top of any existing future premium_until.
--   Written only by record_verified_ad_reward() and redeem_premium_credits().
-- ----------------------------------------------------------------------------
create table public.premium_balance (
  user_id            uuid primary key references public.users (id) on delete cascade,
  credits            int not null default 0 check (credits >= 0),
  lifetime_credits   int not null default 0 check (lifetime_credits >= 0),
  lifetime_redeemed  int not null default 0 check (lifetime_redeemed >= 0),
  premium_until      timestamptz,
  updated_at         timestamptz not null default now(),
  constraint premium_balance_lifetime_ge_credits
    check (lifetime_credits >= credits + lifetime_redeemed)
);

create trigger premium_balance_set_updated_at
  before update on public.premium_balance
  for each row execute function public.set_updated_at();

-- ----------------------------------------------------------------------------
-- subscriptions: mirror of Stripe subscriptions, written by the webhook
-- handler through sync_stripe_subscription(). One row per Stripe subscription.
-- ----------------------------------------------------------------------------
create table public.subscriptions (
  id                   uuid primary key default gen_random_uuid(),
  user_id              uuid not null references public.users (id) on delete cascade,
  provider             text not null default 'stripe' check (provider = 'stripe'),
  provider_sub_id      text not null unique,
  provider_customer_id text,
  price_id             text,
  plan_interval        text check (plan_interval in ('month', 'year')),
  status               public.subscription_status not null,
  current_period_start timestamptz,
  current_period_end   timestamptz,
  cancel_at_period_end boolean not null default false,
  canceled_at          timestamptz,
  last_event_id        text,
  last_event_at        timestamptz,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  constraint subscriptions_period_order
    check (current_period_start is null or current_period_end is null
           or current_period_end >= current_period_start)
);

comment on column public.subscriptions.provider_sub_id is
  'Stripe subscription id (sub_...). Unique key for webhook upserts.';
comment on column public.subscriptions.last_event_at is
  'Stripe event created time. Older events are ignored, so out-of-order webhooks cannot roll back state.';

create index subscriptions_user_idx on public.subscriptions (user_id);
create index subscriptions_active_idx
  on public.subscriptions (user_id, current_period_end desc)
  where status in ('active', 'trialing', 'past_due');

create trigger subscriptions_set_updated_at
  before update on public.subscriptions
  for each row execute function public.set_updated_at();
