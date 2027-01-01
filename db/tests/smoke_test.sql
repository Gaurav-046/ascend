\set ON_ERROR_STOP 1
-- Ascend smoke test: run on a fresh scratch database after all migrations.
-- Checks curve helpers, RLS isolation, ad credits, premium conversion and
-- stacking, Stripe sync, and ledger constraints. Ends with "ALL TESTS PASSED".

create schema if not exists tests;
grant usage on schema tests to authenticated, anon, service_role;

create or replace function tests.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  if p_cond is not true then raise exception 'FAIL: %', p_msg; end if;
  raise notice 'ok: %', p_msg;
end $$;

create or replace function tests.expect_fail(p_sql text, p_msg text) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    raise notice 'ok (denied %): %', sqlstate, p_msg;
    return;
  end;
  raise exception 'FAIL: expected error but succeeded: %', p_msg;
end $$;

grant execute on all functions in schema tests to authenticated, anon, service_role;

-- ===========================================================================
-- A. Setup + curve helpers (as owner)
-- ===========================================================================
-- On Supabase, public.users.id references auth.users.id. Seed the two auth
-- accounts first so this test also passes on a Supabase-like database.
do $$
begin
  if exists (
    select 1 from pg_catalog.pg_class c
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'auth' and c.relname = 'users'
  ) then
    insert into auth.users (id)
    values ('11111111-1111-1111-1111-111111111111'),
           ('22222222-2222-2222-2222-222222222222')
    on conflict (id) do nothing;
  end if;
end $$;

insert into public.users (id, username, display_name, timezone) values
 ('11111111-1111-1111-1111-111111111111', 'hunter_a', 'Hunter A', 'Asia/Kolkata'),
 ('22222222-2222-2222-2222-222222222222', 'hunter_b', 'Hunter B', 'UTC');

insert into public.workouts (id, slug, name, activity_type, workout_rank, estimated_minutes) values
 ('33333333-3333-3333-3333-333333333333', 'e-rank-push-basics', 'Push Basics', 'strength', 'E', 20);
insert into public.exercises (workout_id, position, name, target_metric, target_value)
 values ('33333333-3333-3333-3333-333333333333', 1, 'Push-ups', 'reps', 20);
insert into public.quests (code, title, scope, xp_reward, discipline_xp) values
 ('daily_quest', 'Daily Quest', 'daily', 50, 50),
 ('rest_day_checkin', 'Rest-Day Check-In', 'daily', 20, 20);

update public.users set total_xp = 5060 where id = '11111111-1111-1111-1111-111111111111';
select tests.ok(
  (select level = 10 and rank = 'D' from public.users where id = '11111111-1111-1111-1111-111111111111'),
  'generated level/rank: 5060 XP -> level 10, rank D');

select tests.ok(
  public.xp_cost(1) = 150 and public.xp_cost(10) = 985 and public.xp_cost(50) = 1930,
  'xp_cost spot values 150 / 985 / 1930');
select tests.ok(
  public.level_from_xp(0) = 1 and public.level_from_xp(149) = 1 and public.level_from_xp(150) = 2
  and public.level_from_xp(5059) = 9 and public.level_from_xp(5060) = 10
  and public.level_from_xp(70424) = 49 and public.level_from_xp(70425) = 50
  and public.level_from_xp(999999) = 50,
  'level_from_xp thresholds incl. level cap');
select tests.ok(
  public.rank_from_level(9) = 'E' and public.rank_from_level(10) = 'D'
  and public.rank_from_level(20) = 'C' and public.rank_from_level(30) = 'B'
  and public.rank_from_level(38) = 'A' and public.rank_from_level(45) = 'S',
  'rank_from_level thresholds');

-- ===========================================================================
-- B. RLS as user A
-- ===========================================================================
set role authenticated;
select set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', false);

select tests.ok((select count(*) from public.users) = 1, 'A sees only own profile');
select tests.ok((select display_name from public.users) = 'Hunter A', 'A sees own row');
select tests.expect_fail($q$insert into public.users (id, display_name) values ('22222222-2222-2222-2222-222222222222', 'Fake')$q$,
  'A cannot create a profile for B');
select tests.expect_fail($q$update public.users set total_xp = 999999$q$,
  'A cannot write own total_xp');
update public.users set display_name = 'Ash';
select tests.ok((select display_name from public.users) = 'Ash', 'A can edit own display_name');
select tests.ok((select count(*) from public.workouts) = 1, 'catalog workouts readable');
select tests.ok((select count(*) from public.exercises) = 1, 'catalog exercises readable');
select tests.ok((select count(*) from public.quests) = 2, 'active quests readable');

insert into public.workout_sessions
  (id, user_id, workout_id, activity_key, activity_type, duration_minutes, intensity, workout_rank, performed_at, local_date)
values
  ('44444444-4444-4444-4444-444444444444', auth.uid(), '33333333-3333-3333-3333-333333333333',
   'workout:33333333-3333-3333-3333-333333333333', 'strength', 30, 'moderate', 'E', now(), current_date);
select tests.ok((select count(*) from public.workout_sessions) = 1, 'A can log own session');
select tests.ok((select xp_awarded from public.workout_sessions) = 0, 'client insert leaves xp_awarded at 0');
select tests.expect_fail($q$insert into public.workout_sessions (user_id, activity_key, activity_type, duration_minutes, local_date)
  values ('22222222-2222-2222-2222-222222222222', 'x', 'strength', 30, current_date)$q$,
  'A cannot log a session for B');
select tests.expect_fail($q$update public.workout_sessions set xp_awarded = 5000$q$,
  'A cannot edit xp_awarded on own session');
select tests.expect_fail($q$delete from public.workout_sessions$q$,
  'A cannot delete sessions');
select tests.expect_fail($q$insert into public.xp_events (user_id, source, amount, local_date, idempotency_key)
  values (auth.uid(), 'workout', 999, current_date, 'x')$q$,
  'A cannot write xp_events');
select tests.expect_fail($q$insert into public.premium_balance (user_id, credits) values (auth.uid(), 100)$q$,
  'A cannot write premium_balance');
select tests.expect_fail($q$insert into public.user_quests (user_id, quest_id, quest_date)
  select auth.uid(), id, current_date from public.quests limit 1$q$,
  'A cannot assign quests');
select tests.expect_fail($q$insert into public.workouts (slug, name, activity_type, estimated_minutes)
  values ('fake-workout', 'Fake', 'strength', 10)$q$,
  'A cannot create catalog workouts');
select tests.expect_fail($q$select public.record_verified_ad_reward(auth.uid(), 'admob', 'hack-1')$q$,
  'A cannot call the ad credit function');

-- ===========================================================================
-- C. RLS as user B
-- ===========================================================================
select set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', false);
select tests.ok((select count(*) from public.workout_sessions) = 0, 'B cannot see A sessions');
select tests.ok((select count(*) from public.users) = 1 and (select display_name from public.users) = 'Hunter B',
  'B sees only own profile');

-- ===========================================================================
-- D. anon: no access
-- ===========================================================================
set role anon;
select tests.expect_fail('select * from public.users', 'anon cannot read users');
select tests.expect_fail('select * from public.workouts', 'anon cannot read workouts');
select tests.expect_fail('select * from public.premium_balance', 'anon cannot read premium_balance');
reset role;

-- ===========================================================================
-- E. Ad credits (service_role)
-- ===========================================================================
set role service_role;
select set_config('request.jwt.claim.sub', '', false);

do $$
declare
  i int;
  r jsonb;
  v_user uuid := '11111111-1111-1111-1111-111111111111';
begin
  for i in 1..5 loop
    r := public.record_verified_ad_reward(v_user, 'admob', 'txn-' || i, 'unit-1', date '2027-01-01',
                                          null, case when i = 1 then 'aaaaaaaa-0000-0000-0000-000000000001'::uuid end);
    if (r->>'credited')::boolean is not true then
      raise exception 'FAIL: ad % was not credited: %', i, r;
    end if;
  end loop;

  -- 6th verified view on the same day: logged, but the daily cap (5) blocks the credit
  r := public.record_verified_ad_reward(v_user, 'admob', 'txn-6', 'unit-1', date '2027-01-01');
  if (r->>'credited')::boolean is true or r->>'status' <> 'verified' then
    raise exception 'FAIL: 6th ad should hit the daily cap: %', r;
  end if;
  raise notice 'ok: 6th ad on the same day is logged but not credited (daily cap 5)';

  -- replay of a credited txn: no double credit
  r := public.record_verified_ad_reward(v_user, 'admob', 'txn-3', 'unit-1', date '2027-01-01');
  if (r->>'duplicate')::boolean is not true or (r->>'credited')::boolean is not true then
    raise exception 'FAIL: duplicate replay of txn-3: %', r;
  end if;

  -- replay of the capped txn: still not credited, no credit appears later
  r := public.record_verified_ad_reward(v_user, 'admob', 'txn-6', 'unit-1', date '2027-01-01');
  if (r->>'duplicate')::boolean is not true or (r->>'credited')::boolean is true then
    raise exception 'FAIL: duplicate replay of capped txn-6: %', r;
  end if;

  -- a second callback that reuses the same claim intent (different txn id) is a duplicate
  r := public.record_verified_ad_reward(v_user, 'admob', 'txn-99', 'unit-1', date '2027-01-01',
                                        null, 'aaaaaaaa-0000-0000-0000-000000000001'::uuid);
  if (r->>'duplicate')::boolean is not true or r->>'status' <> 'credited' then
    raise exception 'FAIL: reused claim intent not deduped: %', r;
  end if;
  raise notice 'ok: duplicate ad callbacks and reused claim intents are idempotent';

  -- later local days: 5 + 5 + 1 credits (balance 16 in total)
  for i in 7..11 loop
    r := public.record_verified_ad_reward(v_user, 'admob', 'txn-' || i, 'unit-1', date '2027-01-02');
    if (r->>'credited')::boolean is not true then raise exception 'FAIL: txn-%', i; end if;
  end loop;
  for i in 12..16 loop
    r := public.record_verified_ad_reward(v_user, 'admob', 'txn-' || i, 'unit-1', date '2027-01-03');
    if (r->>'credited')::boolean is not true then raise exception 'FAIL: txn-%', i; end if;
  end loop;
  r := public.record_verified_ad_reward(v_user, 'admob', 'txn-17', 'unit-1', date '2027-01-04');
  if (r->>'credited')::boolean is not true then raise exception 'FAIL: txn-17'; end if;
end $$;

select tests.ok(
  (select credits = 16 and lifetime_credits = 16 and lifetime_redeemed = 0 from public.premium_balance
    where user_id = '11111111-1111-1111-1111-111111111111'),
  'balance = 16 credits after 16 credited ads');

select tests.ok(
  (select count(*) = 17 from public.ad_reward_events where user_id = '11111111-1111-1111-1111-111111111111'),
  'all 17 ad views are logged (16 credited + 1 capped)');

reset role;

-- ===========================================================================
-- F. Redeem 8 credits -> +7 days, stacking on existing future premium_until
-- ===========================================================================
set role authenticated;
select set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', false);

do $$
declare
  r1 record;
  r2 record;
  v_failed boolean := false;
begin
  select * into r1 from public.redeem_premium_credits();
  if r1.credits <> 8 then raise exception 'FAIL: redeem 1 credits left = %', r1.credits; end if;
  if abs(extract(epoch from (r1.premium_until - (now() + interval '7 days')))) > 120 then
    raise exception 'FAIL: redeem 1 premium_until = % (expected now + 7 days)', r1.premium_until;
  end if;

  -- second redeem must stack onto the first future premium_until
  select * into r2 from public.redeem_premium_credits();
  if r2.credits <> 0 then raise exception 'FAIL: redeem 2 credits left = %', r2.credits; end if;
  if r2.premium_until <> r1.premium_until + interval '7 days' then
    raise exception 'FAIL: stacking: r1 = %, r2 = %', r1.premium_until, r2.premium_until;
  end if;
  raise notice 'ok: 8 credits -> +7 days; second redeem stacks to +14 days (until %)', r2.premium_until;

  -- only 2 credits left: third redeem must fail and change nothing
  begin
    perform * from public.redeem_premium_credits();
  exception when others then
    v_failed := true;
    raise notice 'ok: redeem with 2 credits rejected: %', sqlerrm;
  end;
  if not v_failed then raise exception 'FAIL: redeem with 2 credits succeeded'; end if;
end $$;

select tests.ok(
  (select credits = 0 and lifetime_redeemed = 16 from public.premium_balance
    where user_id = '11111111-1111-1111-1111-111111111111'),
  'after 2 redemptions: credits = 0, lifetime_redeemed = 16');
select tests.ok(public.has_premium() = true, 'A has premium after redeeming');
select tests.ok(
  (select count(*) = 17 from public.ad_reward_events where user_id = auth.uid()),
  'A sees own ad history');
reset role;

-- B has no premium and sees none of A's reward rows
set role authenticated;
select set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', false);
select tests.ok(public.has_premium() = false, 'B has no premium');
select tests.ok(
  (select count(*) from public.ad_reward_events) = 0
  and (select count(*) from public.premium_balance) = 0
  and (select count(*) from public.xp_events) = 0,
  'B sees no reward rows of A');
reset role;

-- ===========================================================================
-- G. Stripe subscription sync (service_role)
-- ===========================================================================
set role service_role;
select set_config('request.jwt.claim.sub', '', false);

do $$
declare
  r jsonb;
  v_user uuid := '22222222-2222-2222-2222-222222222222';
begin
  r := public.sync_stripe_subscription(
    p_user => v_user, p_provider_sub_id => 'sub_test_1', p_status => 'active',
    p_provider_customer_id => 'cus_1', p_price_id => 'price_month', p_plan_interval => 'month',
    p_current_period_start => now(), p_current_period_end => now() + interval '30 days',
    p_event_id => 'evt_2', p_event_created => now() - interval '2 minutes');
  if (r->>'stale')::boolean then raise exception 'FAIL: insert marked stale: %', r; end if;

  -- late, older event must NOT roll the status back
  r := public.sync_stripe_subscription(
    p_user => v_user, p_provider_sub_id => 'sub_test_1', p_status => 'past_due',
    p_event_id => 'evt_1', p_event_created => now() - interval '10 minutes');
  if (r->>'stale')::boolean is not true or r->>'status' <> 'active' then
    raise exception 'FAIL: stale event was applied: %', r;
  end if;

  -- newer event: cancel
  r := public.sync_stripe_subscription(
    p_user => v_user, p_provider_sub_id => 'sub_test_1', p_status => 'canceled',
    p_cancel_at_period_end => true, p_canceled_at => now(),
    p_event_id => 'evt_3', p_event_created => now());
  if (r->>'stale')::boolean or r->>'status' <> 'canceled' then
    raise exception 'FAIL: newer event not applied: %', r;
  end if;
  if r->>'current_period_end' is null then
    raise exception 'FAIL: period end lost on update';
  end if;
  raise notice 'ok: Stripe sync insert, stale guard, newer update';

  r := public.sync_stripe_subscription(
    p_user => v_user, p_provider_sub_id => 'sub_test_2', p_status => 'active',
    p_provider_customer_id => 'cus_1', p_price_id => 'price_year', p_plan_interval => 'year',
    p_current_period_start => now(), p_current_period_end => now() + interval '365 days',
    p_event_id => 'evt_4', p_event_created => now() + interval '1 second');
  if (r->>'stale')::boolean then raise exception 'FAIL: second sub insert: %', r; end if;
end $$;
reset role;

set role authenticated;
select set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', false);
select tests.ok((select count(*) from public.subscriptions) = 2, 'B sees own 2 subscription rows');
select tests.ok(public.has_premium() = true, 'B has premium from active subscription');
select tests.ok(
  abs(extract(epoch from (public.my_premium_until() - (now() + interval '365 days')))) < 120,
  'premium_access_until uses the active subscription period end');
reset role;

set role authenticated;
select set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', false);
select tests.ok((select count(*) from public.subscriptions) = 0, 'A sees no subscriptions of B');
select tests.ok(
  abs(extract(epoch from (public.my_premium_until() - (now() + interval '14 days')))) < 120,
  'premium_access_until for A = now + 14 days (ad credit stacking)');
select tests.expect_fail($q$select public.sync_stripe_subscription('22222222-2222-2222-2222-222222222222','sub_hack','active')$q$,
  'client cannot call Stripe sync');
reset role;

-- ===========================================================================
-- H. Ledger constraints
-- ===========================================================================
do $$
begin
  begin
    insert into public.xp_events (user_id, source, amount, strength_xp, local_date, idempotency_key)
    values ('11111111-1111-1111-1111-111111111111', 'workout', 100, 150, current_date, 'bad-sum');
    raise exception 'FAIL: stat sum > amount accepted';
  exception when check_violation then
    raise notice 'ok: xp_events rejects stat sum > amount';
  end;

  insert into public.xp_events (user_id, source, amount, strength_xp, session_id, local_date, idempotency_key)
  values ('11111111-1111-1111-1111-111111111111', 'workout', 150, 150,
          '44444444-4444-4444-4444-444444444444', current_date, 'session:44444444-4444-4444-4444-444444444444');
  begin
    insert into public.xp_events (user_id, source, amount, strength_xp, session_id, local_date, idempotency_key)
    values ('11111111-1111-1111-1111-111111111111', 'workout', 150, 150,
            '44444444-4444-4444-4444-444444444444', current_date, 'session:44444444-4444-4444-4444-444444444444');
    raise exception 'FAIL: duplicate idempotency key accepted';
  exception when unique_violation then
    raise notice 'ok: xp_events rejects duplicate idempotency_key';
  end;

  insert into public.xp_events (user_id, source, amount, discipline_xp, milestone_code, local_date, idempotency_key)
  values ('11111111-1111-1111-1111-111111111111', 'milestone', 200, 200, 'streak_7', current_date, 'm1');
  begin
    insert into public.xp_events (user_id, source, amount, discipline_xp, milestone_code, local_date, idempotency_key)
    values ('11111111-1111-1111-1111-111111111111', 'milestone', 200, 200, 'streak_7', current_date, 'm2');
    raise exception 'FAIL: milestone paid twice';
  exception when unique_violation then
    raise notice 'ok: milestone pays once per user';
  end;
end $$;

select 'ALL TESTS PASSED' as result;
