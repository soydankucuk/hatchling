-- 30-day simulation (docs/09 M2 accept): Istanbul + New York, one missed day covered, one lapse that puts
-- the creature to sleep. Day statuses that the processor (migration 0300) will write are set by hand here
-- ("processor stand-in"); once process_day_closures exists the stand-ins can be replaced by calls to it.
-- XP per full day with the shared goal: 2 + 2 + 6 (both on the shared goal) + 10 (day complete) = 20.
begin;
select plan(27);

select tests.travel_to('2026-11-01 00:00:00+00');
select set_config('t.c', tests.make_couple('a', 'b', 'Europe/Istanbul', 'America/New_York')::text, true);
select set_config('t.g', tests.make_goal(current_setting('t.c')::uuid)::text, true);

-- One simulated day: a checks in at 12:00 Istanbul, b at 12:00 New York (their own local day D).
create function tests.sim_day(p_day date, p_a boolean, p_b boolean) returns void
language plpgsql as $$
begin
  if p_a then
    perform tests.travel_to((p_day::timestamp + interval '9 hours') at time zone 'UTC');
    perform tests.act_as(tests.uid('a'));
    perform public.submit_checkin(gen_random_uuid(), current_setting('t.g')::uuid, 'honor', null, null);
    perform tests.reset_role();
  end if;
  if p_b then
    perform tests.travel_to((p_day::timestamp + interval '17 hours') at time zone 'UTC');
    perform tests.act_as(tests.uid('b'));
    perform public.submit_checkin(gen_random_uuid(), current_setting('t.g')::uuid, 'honor', null, null);
    perform tests.reset_role();
  end if;
end;
$$;

create function tests.sim_state() returns text
language sql as $$
  select row(c.current_streak, c.best_streak, c.missed_streak, cr.xp, cr.stage, cr.state)::text
  from public.couples c join public.creatures cr on cr.couple_id = c.id where c.id = current_setting('t.c')::uuid;
$$;

-- ---------- days 1-10: everything is done ----------
select tests.sim_day(d::date, true, true) from generate_series('2026-11-01'::date, '2026-11-03'::date, '1 day') d;
select is(tests.sim_state(), '(3,3,0,60,1,awake)', 'day 3: 60 XP, hatched, streak 3');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'hatched'), 1, 'hatched once');
select tests.sim_day(d::date, true, true) from generate_series('2026-11-04'::date, '2026-11-10'::date, '1 day') d;
select is(tests.sim_state(), '(10,10,0,200,2,awake)', 'day 10: 200 XP = stage 2 (Pup), streak 10');
select is((select payload::text from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'evolved'), '{"to": 2, "from": 1}', 'evolved 1 -> 2');

-- ---------- day 11: only a checks in; the window closes; a covers ----------
select tests.sim_day('2026-11-11', true, false);
select is((select status::text from public.couple_days where couple_id = current_setting('t.c')::uuid and day = '2026-11-11'), 'open', 'day 11: still open with one check-in');
-- processor stand-in: closes_at = New York 2026-11-12 00:00 + 3 h = 08:00Z passed
select tests.travel_to('2026-11-12 08:30:00+00');
update public.couple_days set status = 'partial_rescuable' where couple_id = current_setting('t.c')::uuid and day = '2026-11-11';
select tests.act_as(tests.uid('b'));
select throws_ok($$select public.use_cover_token('2026-11-11')$$, 'P0001', 'ERR_CANNOT_COVER_SELF', 'b (who missed) cannot cover');
select tests.act_as(tests.uid('a'));
select is(public.use_cover_token('2026-11-11') ->> 'tokens_left', '1', 'a covers day 11: 1 token left');
select tests.reset_role();
select is(tests.sim_state(), '(11,11,0,202,2,awake)', 'day 11 covered: streak 11, only a''s own 2 XP, no bonus');

-- ---------- days 12-13 ----------
select tests.sim_day(d::date, true, true) from generate_series('2026-11-12'::date, '2026-11-13'::date, '1 day') d;
select is(tests.sim_state(), '(13,13,0,242,2,awake)', 'day 13: streak 13');

-- ---------- days 14-15: nobody checks in -> missed -> sleepy ----------
select tests.travel_to('2026-11-16 09:00:00+00');   -- both days' closes_at has passed
insert into public.couple_days (couple_id, day, status, closes_at, rescue_ends_at)
select current_setting('t.c')::uuid, d::date, 'missed', w.closes_at, w.rescue_ends_at
from generate_series('2026-11-14'::date, '2026-11-15'::date, '1 day') d, lateral public.day_window(current_setting('t.c')::uuid, d::date) w;
select public.recompute_streak(current_setting('t.c')::uuid);
select is(tests.sim_state(), '(0,13,2,242,2,sleepy)', 'T-GR-006: two missed days: streak 0, best 13, sleepy');
select is((select count(*)::int from public.push_outbox where type = 'fell_asleep'), 2, 'fell_asleep push to both members');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'fell_asleep'), 1, 'fell_asleep event');

-- ---------- day 16: complete -> wakes ----------
select tests.sim_day('2026-11-16', true, true);
select is(tests.sim_state(), '(1,13,0,262,2,awake)', 'T-GR-007: day 16 wakes the creature, streak restarts at 1');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'woke_up'), 1, 'woke_up event');

-- ---------- days 17-30 ----------
select tests.sim_day(d::date, true, true) from generate_series('2026-11-17'::date, '2026-11-30'::date, '1 day') d;
select is(tests.sim_state(), '(15,15,0,542,2,awake)', 'day 30: streak 15, best 15, 542 XP, stage 2');

-- ---------- totals ----------
select is((select array_agg(s || ':' || n order by s) from (
            select status::text s, count(*) n from public.couple_days where couple_id = current_setting('t.c')::uuid group by status) q),
  array['complete:27', 'covered:1', 'missed:2'], '30 day rows: 27 complete, 1 covered, 2 missed');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'day_complete'), 27, '27 day_complete events');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'covered'), 1, 'one covered event');
select is((select array_agg(payload ->> 'days' order by (payload ->> 'days')::int) from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'streak_milestone'),
  array['3', '7', '14'], 'streak milestones 3, 7, 14 once each');
select is((select array_agg(cover_tokens order by role) from public.couple_members where couple_id = current_setting('t.c')::uuid), array[1, 2], 'tokens: owner a 1, partner b 2');
select is((select sum(xp_awarded)::int from public.couple_days where couple_id = current_setting('t.c')::uuid), 542, 'sum of day XP equals the creature XP');
select is((select max(daily) from (select sum(xp_awarded) daily from public.goal_checkins where couple_id = current_setting('t.c')::uuid group by user_id, local_day) q)::int, 2, 'no user above the daily cap');

-- ---------- Home state at the end (b, New York) ----------
select tests.travel_to('2026-11-30 18:00:00+00');
select tests.act_as(tests.uid('b'));
select set_config('t.h', public.get_home_state()::text, true);
select tests.reset_role();
select is(current_setting('t.h')::jsonb #>> '{couple,current_streak}', '15', 'home: streak 15');
select is(current_setting('t.h')::jsonb #>> '{creature,mood}', 'celebrating', 'home: celebrating after a complete day');
select is(current_setting('t.h')::jsonb #>> '{creature,next_stage_xp}', '700', 'home: next stage at 700');
select is(current_setting('t.h')::jsonb #>> '{me,cover_tokens}', '2', 'home: b has 2 tokens');
select is(current_setting('t.h')::jsonb #>> '{partner,local_day}', '2026-11-30', 'home: a is on Nov 30 too');

select * from finish();
rollback;
