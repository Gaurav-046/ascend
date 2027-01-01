-- ============================================================================
-- Ascend · migration 0005 · reward and billing functions
--
--   redeem_premium_credits()        authenticated RPC
--   record_verified_ad_reward(...)  service_role (ad network SSV callback)
--   sync_stripe_subscription(...)   service_role (Stripe webhook handler)
--   premium_access_until(uuid)      service_role / internal
--   has_premium()                   authenticated RPC (own status)
--
-- Business rules:
--   * 8 credits = +7 days of premium.
--   * Redemption stacks onto max(premium_until, now()), so an existing future
--     premium_until is extended, not replaced.
--   * One verified ad view = 1 credit. Cap: 10 credited views per user per
--     local_date. Replay of the same (network, provider_txn_id) is a no-op.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- redeem_premium_credits()
-- Caller: authenticated user. Redeems 8 credits for +7 days.
-- Locks the balance row, so two parallel calls cannot spend the same credits.
-- ----------------------------------------------------------------------------
create or replace function public.redeem_premium_credits()
returns table (credits int, premium_until timestamptz)
language plpgsql
security definer
set search_path = public, pg_temp
as $fn$
declare
  c_credit_cost constant int          := 8;
  c_period      constant interval     := interval '7 days';
  v_user        uuid                  := auth.uid();
  v_row         public.premium_balance%rowtype;
  v_base        timestamptz;
  v_new_until   timestamptz;
begin
  if v_user is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select * into v_row
  from public.premium_balance
  where user_id = v_user
  for update;

  if not found then
    raise exception 'no premium balance for user' using errcode = 'P0002';
  end if;

  if v_row.credits < c_credit_cost then
    raise exception 'not enough credits: have %, need %', v_row.credits, c_credit_cost
      using errcode = 'P0001';
  end if;

  v_base := greatest(coalesce(v_row.premium_until, now()), now());
  v_new_until := v_base + c_period;

  -- Table alias is required: the OUT parameters are also named credits and
  -- premium_until.
  update public.premium_balance pb
     set credits = pb.credits - c_credit_cost,
         lifetime_redeemed = pb.lifetime_redeemed + c_credit_cost,
         premium_until = v_new_until
   where pb.user_id = v_user;

  return query select v_row.credits - c_credit_cost, v_new_until;
end
$fn$;

comment on function public.redeem_premium_credits() is
  'Authenticated RPC. Converts 8 ad credits into +7 days of premium, stacked on max(premium_until, now()).';

-- ----------------------------------------------------------------------------
-- record_verified_ad_reward()
-- Caller: service_role (ad network server-side verification callback).
-- Idempotent on (p_network, p_provider_txn_id).
-- Returns: {event_id, status, credited, duplicate, credits_awarded, balance}
-- ----------------------------------------------------------------------------
create or replace function public.record_verified_ad_reward(
  p_user             uuid,
  p_network          text,
  p_provider_txn_id  text,
  p_ad_unit          text default null,
  p_local_date       date default null,
  p_raw_payload      jsonb default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $fn$
declare
  c_credits_per_ad      constant int := 1;
  c_daily_ad_credit_cap constant int := 10;
  v_event_id   bigint;
  v_today      date := coalesce(p_local_date, (now() at time zone 'UTC')::date);
  v_count      int;
  v_credits    int;
  v_credited   boolean := false;
begin
  if p_user is null or p_network is null or p_provider_txn_id is null then
    raise exception 'p_user, p_network and p_provider_txn_id are required'
      using errcode = '22004';
  end if;

  -- Log the verified view. A duplicate callback returns the first outcome.
  insert into public.ad_reward_events
    (user_id, network, provider_txn_id, ad_unit, status, credits_awarded,
     local_date, verified_at, raw_payload)
  values
    (p_user, p_network, p_provider_txn_id, p_ad_unit, 'verified', 0,
     v_today, now(), p_raw_payload)
  on conflict (network, provider_txn_id) do nothing
  returning id into v_event_id;

  if v_event_id is null then
    return (
      select jsonb_build_object(
        'event_id', e.id,
        'status', e.status,
        'credited', e.status = 'credited',
        'duplicate', true,
        'credits_awarded', e.credits_awarded
      )
      from public.ad_reward_events e
      where e.network = p_network and e.provider_txn_id = p_provider_txn_id
    );
  end if;

  -- Serialize parallel callbacks for the same user on the balance row.
  insert into public.premium_balance (user_id)
  values (p_user)
  on conflict (user_id) do nothing;

  perform 1 from public.premium_balance where user_id = p_user for update;

  select count(*) into v_count
  from public.ad_reward_events
  where user_id = p_user
    and local_date = v_today
    and status = 'credited';

  if v_count < c_daily_ad_credit_cap then
    update public.ad_reward_events
       set status = 'credited',
           credits_awarded = c_credits_per_ad,
           credited_at = now()
     where id = v_event_id;

    update public.premium_balance
       set credits = credits + c_credits_per_ad,
           lifetime_credits = lifetime_credits + c_credits_per_ad
     where user_id = p_user
    returning credits into v_credits;

    v_credited := true;
  else
    -- Daily cap reached. The view stays logged as 'verified' with 0 credits.
    select credits into v_credits
    from public.premium_balance
    where user_id = p_user;
  end if;

  return jsonb_build_object(
    'event_id', v_event_id,
    'status', case when v_credited then 'credited' else 'verified' end,
    'credited', v_credited,
    'duplicate', false,
    'credits_awarded', case when v_credited then c_credits_per_ad else 0 end,
    'balance', v_credits
  );
end
$fn$;

comment on function public.record_verified_ad_reward(uuid, text, text, text, date, jsonb) is
  'Service-role RPC. Logs one verified ad view and adds 1 credit (max 10 credited views per user per local_date). Idempotent on network + provider txn id.';

-- ----------------------------------------------------------------------------
-- sync_stripe_subscription()
-- Caller: service_role (Stripe webhook handler).
-- Upserts one Stripe subscription by provider_sub_id.
-- Events older than the stored last_event_at are ignored (stale = true), so
-- out-of-order webhook delivery cannot roll state back.
-- Returns: {id, user_id, status, current_period_end, stale}
-- ----------------------------------------------------------------------------
create or replace function public.sync_stripe_subscription(
  p_user                 uuid,
  p_provider_sub_id      text,
  p_status               public.subscription_status,
  p_provider_customer_id text default null,
  p_price_id             text default null,
  p_plan_interval        text default null,
  p_current_period_start timestamptz default null,
  p_current_period_end   timestamptz default null,
  p_cancel_at_period_end boolean default false,
  p_canceled_at          timestamptz default null,
  p_event_id             text default null,
  p_event_created        timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $fn$
declare
  v_row   public.subscriptions%rowtype;
  v_stale boolean := false;
begin
  if p_user is null or p_provider_sub_id is null or p_status is null then
    raise exception 'p_user, p_provider_sub_id and p_status are required'
      using errcode = '22004';
  end if;

  if p_plan_interval is not null and p_plan_interval not in ('month', 'year') then
    raise exception 'p_plan_interval must be month or year' using errcode = '22023';
  end if;

  insert into public.subscriptions as s (
    user_id, provider_sub_id, provider_customer_id, price_id, plan_interval,
    status, current_period_start, current_period_end, cancel_at_period_end,
    canceled_at, last_event_id, last_event_at
  )
  values (
    p_user, p_provider_sub_id, p_provider_customer_id, p_price_id, p_plan_interval,
    p_status, p_current_period_start, p_current_period_end, p_cancel_at_period_end,
    p_canceled_at, p_event_id, coalesce(p_event_created, now())
  )
  on conflict (provider_sub_id) do update set
    provider_customer_id = coalesce(excluded.provider_customer_id, s.provider_customer_id),
    price_id             = coalesce(excluded.price_id, s.price_id),
    plan_interval        = coalesce(excluded.plan_interval, s.plan_interval),
    status               = excluded.status,
    current_period_start = coalesce(excluded.current_period_start, s.current_period_start),
    current_period_end   = coalesce(excluded.current_period_end, s.current_period_end),
    cancel_at_period_end = excluded.cancel_at_period_end,
    canceled_at          = excluded.canceled_at,
    last_event_id        = excluded.last_event_id,
    last_event_at        = excluded.last_event_at
  where s.last_event_at is null
     or excluded.last_event_at >= s.last_event_at
  returning s.* into v_row;

  if not found then
    v_stale := true;
    select * into v_row
    from public.subscriptions
    where provider_sub_id = p_provider_sub_id;
  end if;

  return jsonb_build_object(
    'id', v_row.id,
    'user_id', v_row.user_id,
    'status', v_row.status,
    'current_period_end', v_row.current_period_end,
    'stale', v_stale
  );
end
$fn$;

comment on function public.sync_stripe_subscription(uuid, text, public.subscription_status, text, text, text, timestamptz, timestamptz, boolean, timestamptz, text, timestamptz) is
  'Service-role RPC. Upserts a Stripe subscription by provider_sub_id. Ignores events older than the stored event time.';

-- ----------------------------------------------------------------------------
-- premium_access_until(user): the moment premium access ends.
-- The later of the ad-credit premium_until and the current period end of a
-- live subscription.
-- ----------------------------------------------------------------------------
create or replace function public.premium_access_until(p_user uuid)
returns timestamptz
language sql
stable
security definer
set search_path = public, pg_temp
as $fn$
  select greatest(
    coalesce(
      (select pb.premium_until from public.premium_balance pb where pb.user_id = p_user),
      '-infinity'::timestamptz
    ),
    coalesce(
      (select max(s.current_period_end)
         from public.subscriptions s
        where s.user_id = p_user
          and s.status in ('active', 'trialing', 'past_due')),
      '-infinity'::timestamptz
    )
  );
$fn$;

comment on function public.premium_access_until(uuid) is
  'Effective premium end time: max(premium_until, live subscription period end). -infinity when no premium.';

-- ----------------------------------------------------------------------------
-- my_premium_until(): own premium end time for the authenticated caller.
-- ----------------------------------------------------------------------------
create or replace function public.my_premium_until()
returns timestamptz
language sql
stable
security definer
set search_path = public, pg_temp
as $fn$
  select public.premium_access_until(auth.uid());
$fn$;

comment on function public.my_premium_until() is
  'Authenticated RPC. Effective premium end time of the caller. -infinity when no premium.';

-- ----------------------------------------------------------------------------
-- has_premium(): own premium status for the authenticated caller.
-- Use in RLS policies of future premium-only tables.
-- ----------------------------------------------------------------------------
create or replace function public.has_premium()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $fn$
  select coalesce(public.my_premium_until() > now(), false);
$fn$;

comment on function public.has_premium() is
  'True when the authenticated user has ad-credit premium or a live subscription.';

-- ----------------------------------------------------------------------------
-- Function privileges
-- ----------------------------------------------------------------------------
-- Pure helpers used by generated columns: readable by all roles.
grant execute on function public.xp_cost(int) to anon, authenticated, service_role;
grant execute on function public.level_from_xp(bigint) to anon, authenticated, service_role;
grant execute on function public.rank_from_level(int) to anon, authenticated, service_role;

-- Client RPCs
revoke all on function public.redeem_premium_credits() from public, anon;
grant execute on function public.redeem_premium_credits() to authenticated;

revoke all on function public.my_premium_until() from public, anon;
grant execute on function public.my_premium_until() to authenticated;

revoke all on function public.has_premium() from public, anon;
grant execute on function public.has_premium() to authenticated;

-- Backend-only RPCs
revoke all on function public.record_verified_ad_reward(uuid, text, text, text, date, jsonb)
  from public, anon, authenticated;
grant execute on function public.record_verified_ad_reward(uuid, text, text, text, date, jsonb)
  to service_role;

revoke all on function public.sync_stripe_subscription(
  uuid, text, public.subscription_status, text, text, text,
  timestamptz, timestamptz, boolean, timestamptz, text, timestamptz)
  from public, anon, authenticated;
grant execute on function public.sync_stripe_subscription(
  uuid, text, public.subscription_status, text, text, text,
  timestamptz, timestamptz, boolean, timestamptz, text, timestamptz)
  to service_role;

revoke all on function public.premium_access_until(uuid) from public, anon, authenticated;
grant execute on function public.premium_access_until(uuid) to service_role;
