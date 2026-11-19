-- apply_stage_logic (GR-020..022, T-GR-012), recompute_streak (GR-035/036, T-GR-014),
-- sleep and wake (GR-050/051, T-GR-006/007), RLS on check-in data (T-GR-019/020)
begin;
select plan(35);

select tests.travel_to('2026-11-20 10:00:00+00');

-- ---------- stages ----------
select set_config('t.c', tests.make_couple('a', 'b')::text, true);
select set_config('t.g', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('a'))::text, true);
select set_config('t.g2', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('a'))::text, true);
update public.creatures set xp = 48 where couple_id = current_setting('t.c')::uuid;
select tests.act_as(tests.uid('a'));
select set_config('t.h', public.submit_checkin(gen_random_uuid(), current_setting('t.g')::uuid, 'honor', null, null)::text, true);
select tests.reset_role();
select is(current_setting('t.h')::jsonb ->> 'hatched', 'true', 'hatch: response says hatched');
select is(current_setting('t.h')::jsonb -> 'evolved', 'null'::jsonb, 'hatch: 0 -> 1 is not reported as evolved');
select is((select row(stage, xp, hatched_at is not null)::text from public.creatures where couple_id = current_setting('t.c')::uuid),
  '(1,50,t)', 'T-GR-012: stage 1 at 50 XP, hatched_at set');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'hatched'), 1, 'event hatched');
select is((select count(*)::int from public.push_outbox where type = 'hatched' and user_id in (tests.uid('a'), tests.uid('b'))), 2, 'hatched push to both members');

-- XP jump over several stages: one event per stage
update public.creatures set stage = 0, xp = 250, hatched_at = null where couple_id = current_setting('t.c')::uuid;
delete from public.couple_events where couple_id = current_setting('t.c')::uuid;
delete from public.push_outbox;
select is(public.apply_stage_logic(current_setting('t.c')::uuid) ->> 'to', '2', 'multi-stage jump: ends at stage 2');
select is((select array_agg(type::text order by created_at, type) from public.couple_events where couple_id = current_setting('t.c')::uuid),
  array['hatched', 'evolved'], 'multi-stage jump: hatched + evolved events');
select is((select payload::text from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'evolved'),
  '{"to": 2, "from": 1}', 'evolved payload carries from/to');
select is(public.apply_stage_logic(current_setting('t.c')::uuid) ->> 'to', '2', 'second call is a no-op');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.c')::uuid), 2, 'no duplicate events');

-- free cap at stage 3, Plus retro-unlock, monotonic after Plus ends (a new day each step: milestone pushes are capped per day)
select tests.travel_to('2026-11-21 10:00:00+00');
update public.creatures set xp = 5000 where couple_id = current_setting('t.c')::uuid;
select is(public.apply_stage_logic(current_setting('t.c')::uuid) ->> 'to', '3', 'free couple is capped at stage 3 (XP keeps growing)');
select tests.travel_to('2026-11-22 10:00:00+00');
insert into public.user_entitlements (user_id, plus, expires_at) values (tests.uid('b'), true, '2027-01-01');
select is(public.apply_stage_logic(current_setting('t.c')::uuid) ->> 'to', '4', 'Plus of either member unlocks stage 4 retroactively');
select is((select payload::text from public.couple_events where couple_id = current_setting('t.c')::uuid and payload ->> 'to' = '4'),
  '{"to": 4, "from": 3}', 'evolved event 3 -> 4');
select is((select count(*)::int from public.push_outbox where type = 'evolved' and user_id = tests.uid('a')), 3, 'one evolved push per stage (2, 3, 4) for each member');
update public.user_entitlements set plus = false where user_id = tests.uid('b');
select public.apply_stage_logic(current_setting('t.c')::uuid);
select is((select stage::int from public.creatures where couple_id = current_setting('t.c')::uuid), 4, 'GR-015: stage never decreases when Plus ends');

-- ---------- recompute_streak (T-GR-014) ----------
select set_config('t.s', tests.make_couple('s1', 's2')::text, true);
insert into public.couple_days (couple_id, day, status, closes_at, rescue_ends_at)
select current_setting('t.s')::uuid, d::date, st::public.day_status, '2026-11-20 03:00+00', '2026-11-21 03:00+00'
from (values ('2026-11-10', 'complete'), ('2026-11-11', 'complete'), ('2026-11-12', 'complete'),
             ('2026-11-13', 'missed'),
             ('2026-11-14', 'complete'), ('2026-11-15', 'paused'), ('2026-11-16', 'complete'),
             ('2026-11-17', 'complete'), ('2026-11-18', 'open')) v(d, st);
select public.recompute_streak(current_setting('t.s')::uuid);
select is((select row(current_streak, best_streak, last_complete_day, missed_streak)::text from public.couples where id = current_setting('t.s')::uuid),
  '(3,3,2026-11-17,0)', 'streak stops at the missed day, skips paused, ignores open at the tail');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.s')::uuid and type = 'streak_milestone'), 1, 'GR-036: milestone event at 3');
select public.recompute_streak(current_setting('t.s')::uuid);
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.s')::uuid and type = 'streak_milestone'), 1, 'recompute is idempotent (no second milestone)');
update public.couple_days set status = 'covered', covered_by = tests.uid('s1') where couple_id = current_setting('t.s')::uuid and day = '2026-11-13';
select public.recompute_streak(current_setting('t.s')::uuid);
select is((select row(current_streak, best_streak)::text from public.couples where id = current_setting('t.s')::uuid),
  '(7,7)', 'T-GR-014: a late cover merges two runs into one streak');
select is((select array_agg(payload ->> 'days' order by payload ->> 'days') from public.couple_events where couple_id = current_setting('t.s')::uuid and type = 'streak_milestone'),
  array['3', '7'], 'GR-036: milestone events 3 and 7');
update public.couple_days set status = 'missed' where couple_id = current_setting('t.s')::uuid and day = '2026-11-17';
select public.recompute_streak(current_setting('t.s')::uuid);
select is((select row(current_streak, best_streak, missed_streak)::text from public.couples where id = current_setting('t.s')::uuid),
  '(0,7,1)', 'best_streak is kept; missed tail counted');

-- ---------- sleep (T-GR-006) and wake (T-GR-007) ----------
select set_config('t.z', tests.make_couple('z1', 'z2')::text, true);
select set_config('t.zg', tests.make_goal(current_setting('t.z')::uuid)::text, true);
insert into public.couple_days (couple_id, day, status, closes_at, rescue_ends_at)
select current_setting('t.z')::uuid, d::date, st::public.day_status, w.closes_at, w.rescue_ends_at
from (values ('2026-11-18', 'missed'), ('2026-11-19', 'missed'), ('2026-11-20', 'open')) v(d, st),
     lateral public.day_window(current_setting('t.z')::uuid, v.d::date) w;
select public.recompute_streak(current_setting('t.z')::uuid);
select is((select state::text from public.creatures where couple_id = current_setting('t.z')::uuid), 'sleepy', 'T-GR-006: two missed days -> sleepy');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.z')::uuid and type = 'fell_asleep'), 1, 'event fell_asleep');
select is((select count(*)::int from public.push_outbox where type = 'fell_asleep' and user_id in (tests.uid('z1'), tests.uid('z2'))), 2, 'push fell_asleep to both');
select public.recompute_streak(current_setting('t.z')::uuid);
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.z')::uuid and type = 'fell_asleep'), 1, 'sleeping is not repeated');

select tests.act_as(tests.uid('z1'));
select public.submit_checkin(gen_random_uuid(), current_setting('t.zg')::uuid, 'honor', null, null);
select tests.reset_role();
select is((select state::text from public.creatures where couple_id = current_setting('t.z')::uuid), 'sleepy', 'one check-in does not wake the creature');
select tests.act_as(tests.uid('z2'));
select public.submit_checkin(gen_random_uuid(), current_setting('t.zg')::uuid, 'honor', null, null);
select tests.reset_role();
select is((select state::text from public.creatures where couple_id = current_setting('t.z')::uuid), 'awake', 'T-GR-007: a complete day wakes the creature');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.z')::uuid and type = 'woke_up'), 1, 'event woke_up');
select is((select row(current_streak, missed_streak)::text from public.couples where id = current_setting('t.z')::uuid), '(1,0)', 'streak restarts at 1 after the sleep');

-- ---------- RLS (T-GR-019, T-GR-020) ----------
select tests.travel_to('2026-11-20 10:00:00+00');
select set_config('t.r', tests.make_couple('r1', 'r2')::text, true);
select set_config('t.rg', tests.make_goal(current_setting('t.r')::uuid)::text, true);
update public.couple_members set joined_at = '2026-11-20 12:00:00+00' where user_id = tests.uid('r2');
select tests.act_as(tests.uid('r1'));
select public.submit_checkin(gen_random_uuid(), current_setting('t.rg')::uuid, 'honor', null, null);
select is((select count(*)::int from public.goal_checkins where couple_id = current_setting('t.r')::uuid), 1, 'owner sees the check-in');
select tests.reset_role();
insert into public.couple_events (couple_id, type, created_at) values (current_setting('t.r')::uuid, 'hatched', '2026-11-20 10:30:00+00');
select tests.act_as(tests.uid('r2'));
select is((select count(*)::int from public.goal_checkins where couple_id = current_setting('t.r')::uuid), 0, 'T-GR-019: later-joining partner sees no earlier check-ins');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.r')::uuid), 0, 'T-GR-019: ... and no earlier events');
select throws_ok($$insert into public.goal_checkins (id, goal_id, couple_id, user_id, local_day, verification)
  values (gen_random_uuid(), current_setting('t.rg')::uuid, current_setting('t.r')::uuid, tests.uid('r2'), '2026-11-20', 'honor')$$,
  '42501', null, 'T-GR-020: direct INSERT into goal_checkins is denied');
select throws_ok($$update public.creatures set xp = 999999$$, '42501', null, 'T-GR-020: direct UPDATE of creatures is denied');
select throws_ok($$delete from public.couple_days$$, '42501', null, 'T-GR-020: direct DELETE on couple_days is denied');
select tests.reset_role();

select * from finish();
rollback;
