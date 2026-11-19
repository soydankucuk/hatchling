-- submit_checkin game rules: XP (GR-010..014), day cycle (GR-030/031), late window (GR-003),
-- pushes (GR-084). T-GR-001, 002, 011, 013, 015.
begin;
select plan(41);

select tests.travel_to('2026-11-20 10:00:00+00');   -- Friday

-- ---------- couple 1: both members in UTC (T-GR-002) ----------
select set_config('t.c1', tests.make_couple('a', 'b')::text, true);
select set_config('t.gs', tests.make_goal(current_setting('t.c1')::uuid, 'shared')::text, true);
select set_config('t.ga', tests.make_goal(current_setting('t.c1')::uuid, 'personal', tests.uid('a'))::text, true);

select tests.act_as(tests.uid('a'));
select set_config('t.r1', public.submit_checkin('00000000-0000-0000-0000-00000000a001', current_setting('t.gs')::uuid, 'honor', null, null)::text, true);
select is(current_setting('t.r1')::jsonb ->> 'xp_awarded', '2', 'honor check-in earns xp.honor');
select is(current_setting('t.r1')::jsonb ->> 'fed', 'false', 'first check-in does not complete the day');
select is(current_setting('t.r1')::jsonb -> 'day' ->> 'status', 'open', 'day row was created lazily as open');
select is(current_setting('t.r1')::jsonb -> 'creature' ->> 'xp', '2', 'response carries the refreshed creature');
select tests.reset_role();
select is((select closes_at from public.couple_days where couple_id = current_setting('t.c1')::uuid and day = '2026-11-20'),
  '2026-11-21 03:00:00+00'::timestamptz, 'lazy row: closes_at = D+1 00:00 + grace');
select is((select row(engagement, collapse_id, local_day)::text from public.push_outbox
           where user_id = tests.uid('b') and type = 'partner_checked_in'),
  '(t,partner:2026-11-20,2026-11-20)', 'GR-084: partner_checked_in goes to the partner');
select is((select count(*)::int from public.push_outbox where user_id = tests.uid('b') and type = 'refresh'), 1, 'silent refresh goes to the partner');

select tests.act_as(tests.uid('a'));
select public.submit_checkin('00000000-0000-0000-0000-00000000a002', current_setting('t.ga')::uuid, 'honor', null, null);
select tests.reset_role();
select is((select count(*)::int from public.push_outbox where user_id = tests.uid('b') and type = 'partner_checked_in'), 1,
  'GR-084: only the first check-in of the day notifies');

select tests.act_as(tests.uid('b'));
select set_config('t.r2', public.submit_checkin('00000000-0000-0000-0000-00000000b001', current_setting('t.gs')::uuid, 'honor', null, null)::text, true);
select is(current_setting('t.r2')::jsonb ->> 'xp_awarded', '2', 'second member: own XP');
select is(current_setting('t.r2')::jsonb ->> 'bonus_xp', '16', 'second member: shared bonus 6 + day bonus 10');
select is(current_setting('t.r2')::jsonb ->> 'fed', 'true', 'T-GR-002: day became complete now');
select is(current_setting('t.r2')::jsonb -> 'day' ->> 'status', 'complete', 'T-GR-002: day is complete');
select is(current_setting('t.r2')::jsonb -> 'streak' ->> 'current', '1', 'T-GR-002: streak 1');
select tests.reset_role();
select is((select xp from public.creatures where couple_id = current_setting('t.c1')::uuid), 22, 'creature XP = 2 + 2 + 2 + 16');
select is((select row(bonus_awarded, shared_bonus_goals = array[current_setting('t.gs')::uuid])::text
           from public.couple_days where couple_id = current_setting('t.c1')::uuid and day = '2026-11-20'),
  '(t,t)', 'bonus flags recorded');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.c1')::uuid and type = 'day_complete'), 1, 'event day_complete');
select is((select row(current_streak, best_streak, last_complete_day)::text from public.couples where id = current_setting('t.c1')::uuid),
  '(1,1,2026-11-20)', 'couple streak columns written');
select is((select count(*)::int from public.push_outbox where user_id = tests.uid('a') and type = 'partner_checked_in'), 0,
  'no partner_checked_in when the partner already checked in');

-- ---------- couple 2: Istanbul + New York (T-GR-001 lazily, across time zones) ----------
select set_config('t.c2', tests.make_couple('i', 'n', 'Europe/Istanbul', 'America/New_York')::text, true);
select set_config('t.g2', tests.make_goal(current_setting('t.c2')::uuid)::text, true);
select tests.act_as(tests.uid('i'));
select public.submit_checkin(gen_random_uuid(), current_setting('t.g2')::uuid, 'honor', null, null);
select tests.reset_role();
select is((select closes_at from public.couple_days where couple_id = current_setting('t.c2')::uuid and day = '2026-11-20'),
  '2026-11-21 08:00:00+00'::timestamptz, 'T-GR-001: closes_at of the lazily created row');
select is((select rescue_ends_at from public.couple_days where couple_id = current_setting('t.c2')::uuid and day = '2026-11-20'),
  '2026-11-22 08:00:00+00'::timestamptz, 'T-GR-001: rescue_ends_at of the lazily created row');
select tests.act_as(tests.uid('n'));
select is(public.submit_checkin(gen_random_uuid(), current_setting('t.g2')::uuid, 'honor', null, null) -> 'day' ->> 'status',
  'complete', 'one couple day completes across two local calendars');
select tests.reset_role();

-- ---------- couple 3: daily XP cap (T-GR-011), honor XP raised through config ----------
update public.app_config set value = jsonb_set(value, '{xp,honor}', '10') where key = 'game_rules';
select set_config('t.c3', tests.make_couple('k', 'l')::text, true);
select set_config('t.k1', tests.make_goal(current_setting('t.c3')::uuid, 'personal', tests.uid('k'))::text, true);
select set_config('t.k2', tests.make_goal(current_setting('t.c3')::uuid, 'personal', tests.uid('k'))::text, true);
select set_config('t.k3', tests.make_goal(current_setting('t.c3')::uuid, 'personal', tests.uid('k'))::text, true);
select set_config('t.k4', tests.make_goal(current_setting('t.c3')::uuid, 'personal', tests.uid('k'))::text, true);
select tests.act_as(tests.uid('k'));
select is(public.submit_checkin(gen_random_uuid(), current_setting('t.k1')::uuid, 'honor', null, null) ->> 'xp_awarded', '10', 'cap: first 10');
select is(public.submit_checkin(gen_random_uuid(), current_setting('t.k2')::uuid, 'honor', null, null) ->> 'xp_awarded', '10', 'cap: second 10');
select is(public.submit_checkin(gen_random_uuid(), current_setting('t.k3')::uuid, 'honor', null, null) ->> 'xp_awarded', '4', 'cap: only the remaining 4');
select is(public.submit_checkin(gen_random_uuid(), current_setting('t.k4')::uuid, 'honor', null, null) ->> 'xp_awarded', '0', 'cap: nothing left, still recorded');
select tests.reset_role();
select is((select sum(xp_awarded)::int from public.goal_checkins where user_id = tests.uid('k')),
  (public.game_rules() -> 'xp' ->> 'daily_xp_cap_per_user')::int, 'T-GR-011: the day never exceeds the cap');
select is((select count(*)::int from public.goal_checkins where user_id = tests.uid('k')), 4, 'T-GR-011: all four check-ins exist');
select is((select cardinality(done_user_ids) from public.couple_days where couple_id = current_setting('t.c3')::uuid), 1, 'capped check-ins still count as done');

-- ---------- couple 4: solo (pending) couple (T-GR-013) ----------
update public.app_config set value = jsonb_set(value, '{xp,honor}', '2') where key = 'game_rules';
select set_config('t.c4', tests.make_couple('s')::text, true);
select set_config('t.s1', tests.make_goal(current_setting('t.c4')::uuid)::text, true);
select set_config('t.s2', tests.make_goal(current_setting('t.c4')::uuid)::text, true);
select tests.act_as(tests.uid('s'));
select set_config('t.r4', public.submit_checkin(gen_random_uuid(), current_setting('t.s1')::uuid, 'honor', null, null)::text, true);
select is(current_setting('t.r4')::jsonb ->> 'xp_awarded', '1', 'T-GR-013: solo XP is halved');
select is(current_setting('t.r4')::jsonb -> 'day' ->> 'status', 'complete', 'T-GR-013: one member completes the day');
select is(current_setting('t.r4')::jsonb ->> 'bonus_xp', '5', 'T-GR-013: day bonus halved too');
select tests.reset_role();
update public.app_config set value = jsonb_set(value, '{xp,honor}', '1') where key = 'game_rules';
select tests.act_as(tests.uid('s'));
select is(public.submit_checkin(gen_random_uuid(), current_setting('t.s2')::uuid, 'honor', null, null) ->> 'xp_awarded', '1', 'T-GR-013: solo XP has a minimum of 1');
select tests.reset_role();
update public.app_config set value = jsonb_set(value, '{xp,honor}', '2') where key = 'game_rules';
select is((select xp from public.creatures where couple_id = current_setting('t.c4')::uuid), 7, 'solo creature XP = 1 + 5 + 1');
select is((select count(*)::int from public.push_outbox where user_id = tests.uid('s') and type = 'partner_checked_in'), 0, 'solo: nobody to notify');

-- ---------- couple 5: break mode (GR-055) ----------
select set_config('t.c5', tests.make_couple('p1', 'p2')::text, true);
select set_config('t.gp5', tests.make_goal(current_setting('t.c5')::uuid)::text, true);
update public.couples set paused_until = '2026-11-22' where id = current_setting('t.c5')::uuid;
insert into public.couple_pauses (couple_id, starts_on, ends_on, created_by)
values (current_setting('t.c5')::uuid, '2026-11-20', '2026-11-22', tests.uid('p1'));
select tests.act_as(tests.uid('p1'));
select is(public.submit_checkin(gen_random_uuid(), current_setting('t.gp5')::uuid, 'honor', null, null) -> 'day' ->> 'status',
  'paused', 'a day inside a pause is created as paused');
select tests.reset_role();
select is((select count(*)::int from public.push_outbox where user_id = tests.uid('p2') and type = 'partner_checked_in'), 0,
  'paused couple: no partner_checked_in push');
select tests.act_as(tests.uid('p2'));
select is(public.submit_checkin(gen_random_uuid(), current_setting('t.gp5')::uuid, 'honor', null, null) -> 'day' ->> 'status',
  'complete', 'check-ins during a pause still complete the day');
select tests.reset_role();

-- ---------- couple 6: late window (T-GR-015) ----------
select tests.travel_to('2026-11-21 02:59:00+00');
select set_config('t.c6', tests.make_couple('y1', 'y2')::text, true);
select set_config('t.y1', tests.make_goal(current_setting('t.c6')::uuid)::text, true);
select set_config('t.y2', tests.make_goal(current_setting('t.c6')::uuid)::text, true);
select tests.act_as(tests.uid('y1'));
select is(public.submit_checkin(gen_random_uuid(), current_setting('t.y1')::uuid, 'honor', null, null, true) -> 'checkin' ->> 'local_day',
  '2026-11-20', 'T-GR-015: 02:59 -> yesterday is still open, check-in lands on yesterday');
select tests.reset_role();
select is((select count(*)::int from public.push_outbox where user_id = tests.uid('y2') and type = 'partner_checked_in'), 0,
  'late check-in does not send partner_checked_in');
select tests.travel_to('2026-11-21 03:00:00+00');
select tests.act_as(tests.uid('y1'));
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.y2')::uuid, 'honor', null, null, true)$$,
  'P0001', 'ERR_LATE_WINDOW_CLOSED', 'T-GR-015: 03:00 -> ERR_LATE_WINDOW_CLOSED');
select is(public.submit_checkin(gen_random_uuid(), current_setting('t.y2')::uuid, 'honor', null, null) -> 'checkin' ->> 'local_day',
  '2026-11-21', 'a normal check-in at 03:00 lands on today');
select tests.reset_role();

select * from finish();
rollback;
