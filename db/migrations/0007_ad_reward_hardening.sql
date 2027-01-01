-- ============================================================================
-- Ascend · migration 0007 · ad reward hardening (Stage 3)
--
-- 1. Daily cap of counted (credited) ad views is now 5 per user per local day
--    (Stage 2 had 10). Stage 3 requirement: "daily cap of 5 counted credits".
-- 2. claim_intent_id ties one verified view to one server-issued claim intent,
--    so one intent cannot pay out on two different ad transaction ids.
-- 3. record_verified_ad_reward() is replaced with the new cap, the new
--    parameter, and duplicate detection on either key.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- Schema changes
-- ----------------------------------------------------------------------------
alter table public.ad_reward_events
  add column claim_intent_id uuid;

comment on column public.ad_reward_events.claim_intent_id is
  'Nonce from the server-issued claim intent (custom_data). Unique when set: one intent pays once.';

-- NULLs are distinct in a UNIQUE constraint, so rows without an intent are fine.
alter table public.ad_reward_events
  add constraint ad_reward_events_claim_intent_key unique (claim_intent_id);

-- ----------------------------------------------------------------------------
-- Replace the credit function.
-- New parameter order: ..., p_raw_payload, p_claim_intent_id.
-- ----------------------------------------------------------------------------
drop function public.record_verified_ad_reward(uuid, text, text, text, date, jsonb);

create function public.record_verified_ad_reward(
  p_user             uuid,
  p_network          text,
  p_provider_txn_id  text,
  p_ad_unit          text default null,
  p_local_date       date default null,
  p_raw_payload      jsonb default null,
  p_claim_intent_id  uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $fn$
declare
  c_credits_per_ad      constant int := 1;
  c_daily_ad_credit_cap constant int := 5;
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

  -- Log the verified view. A duplicate callback (same network + txn id) or a
  -- reused claim intent returns the first outcome and adds no credit.
  insert into public.ad_reward_events
    (user_id, network, provider_txn_id, ad_unit, claim_intent_id, status,
     credits_awarded, local_date, verified_at, raw_payload)
  values
    (p_user, p_network, p_provider_txn_id, p_ad_unit, p_claim_intent_id,
     'verified', 0, v_today, now(), p_raw_payload)
  on conflict do nothing
  returning id into v_event_id;

  if v_event_id is null then
    return (
      select jsonb_build_object(
        'event_id', e.id,
        'status', e.status,
        'credited', e.status = 'credited',
        'duplicate', true,
        'credits_awarded', e.credits_awarded,
        'balance', (select pb.credits from public.premium_balance pb where pb.user_id = p_user)
      )
      from public.ad_reward_events e
      where (e.network = p_network and e.provider_txn_id = p_provider_txn_id)
         or (p_claim_intent_id is not null and e.claim_intent_id = p_claim_intent_id)
      order by (e.network = p_network and e.provider_txn_id = p_provider_txn_id) desc
      limit 1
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

comment on function public.record_verified_ad_reward(uuid, text, text, text, date, jsonb, uuid) is
  'Service-role RPC. Logs one verified ad view and adds 1 credit (max 5 credited views per user per local_date). Idempotent on network + provider txn id and on claim intent.';

revoke all on function public.record_verified_ad_reward(uuid, text, text, text, date, jsonb, uuid)
  from public, anon, authenticated;
grant execute on function public.record_verified_ad_reward(uuid, text, text, text, date, jsonb, uuid)
  to service_role;
