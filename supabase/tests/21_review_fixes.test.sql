-- Review fixes (altan): late check-in via timezone change, reorder_goals scope
begin;
select plan(8);

select tests.travel_to('2026-11-20 06:00:00+00');   -- Istanbul 09:00 on 11-20, Los Angeles 22:00 on 11-19

-- ---------- 1. timezone trick on a closed, rescuable day ----------
select set_config('t.c1', tests.make_couple('a', 'b', 'Europe/Istanbul', 'Europe/Istanbul')::text, true);
select set_config('t.gs', tests.make_goal(current_setting('t.c1')::uuid, 'shared')::text, true);
insert into public.couple_days (couple_id, day, status, closes_at, rescue_ends_at, done_user_ids)
values (current_setting('t.c1')::uuid, '2026-11-19', 'partial_rescuable',
        '2026-11-20 00:00:00+00', '2026-11-21 00:00:00+00', array[tests.uid('b')]);

select tests.act_as(tests.uid('a'));
select public.update_timezone('America/Los_Angeles');
select throws_ok(
  $$select public.submit_checkin('00000000-0000-0000-0000-00000000c001', current_setting('t.gs')::uuid, 'honor', null, null)$$,
  'ERR_LATE_WINDOW_CLOSED', 'partial_rescuable day cannot be completed by moving the timezone west');
select tests.reset_role();
select is((select status::text from public.couple_days where couple_id = current_setting('t.c1')::uuid and day = '2026-11-19'),
  'partial_rescuable', 'the day stays rescuable');
select is((select count(*)::int from public.goal_checkins where couple_id = current_setting('t.c1')::uuid), 0, 'no check-in was stored');

-- same trick before the processor has run: row still open but closes_at has passed
update public.couple_days set status = 'open' where couple_id = current_setting('t.c1')::uuid and day = '2026-11-19';
select tests.act_as(tests.uid('a'));
select throws_ok(
  $$select public.submit_checkin('00000000-0000-0000-0000-00000000c002', current_setting('t.gs')::uuid, 'honor', null, null)$$,
  'ERR_LATE_WINDOW_CLOSED', 'open day past closes_at (processor late) is closed too');
select tests.reset_role();

-- legit: a still-open day (closes_at in the future) can be checked in after moving west
update public.couple_days set closes_at = '2026-11-20 12:00:00+00' where couple_id = current_setting('t.c1')::uuid and day = '2026-11-19';
select tests.act_as(tests.uid('a'));
select lives_ok(
  $$select public.submit_checkin('00000000-0000-0000-0000-00000000c003', current_setting('t.gs')::uuid, 'honor', null, null)$$,
  'a day that is still open accepts the check-in');
select tests.reset_role();

-- ---------- 2. reorder_goals ignores the partner's personal goals ----------
select set_config('t.c2', tests.make_couple('p', 'q')::text, true);
select set_config('t.pg', tests.make_goal(current_setting('t.c2')::uuid, 'personal', tests.uid('p'))::text, true);
select set_config('t.sg', tests.make_goal(current_setting('t.c2')::uuid, 'shared')::text, true);
update public.goals set position = 7 where id = current_setting('t.pg')::uuid;
update public.goals set position = 8 where id = current_setting('t.sg')::uuid;
select tests.act_as(tests.uid('q'));
select public.reorder_goals(array[current_setting('t.pg')::uuid, current_setting('t.sg')::uuid]);
select tests.reset_role();
select is((select position from public.goals where id = current_setting('t.pg')::uuid), 7, 'partner personal goal position unchanged');
select is((select position from public.goals where id = current_setting('t.sg')::uuid), 1, 'shared goal reordered');

-- own personal goal can still be reordered
select tests.act_as(tests.uid('p'));
select public.reorder_goals(array[current_setting('t.sg')::uuid, current_setting('t.pg')::uuid]);
select tests.reset_role();
select is((select position from public.goals where id = current_setting('t.pg')::uuid), 1, 'own personal goal is reordered');

select * from finish();
rollback;
