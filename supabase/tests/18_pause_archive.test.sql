-- pause_couple / resume_couple (GR-055, T-GR-008 part), archive_couple (docs/05 §1.15)
begin;
select plan(37);

select tests.travel_to('2026-11-20 10:00:00+00');
select set_config('t.c', tests.make_couple('a', 'b')::text, true);
select set_config('t.g', tests.make_goal(current_setting('t.c')::uuid)::text, true);
insert into public.couple_days (couple_id, day, status, closes_at, rescue_ends_at)
select current_setting('t.c')::uuid, '2026-11-20', 'open', w.closes_at, w.rescue_ends_at
from public.day_window(current_setting('t.c')::uuid, '2026-11-20') w;

-- ---------- validation ----------
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.pause_couple(0)$$, 'P0001', 'ERR_VALIDATION', 'days = 0 rejected');
select throws_ok($$select public.pause_couple(15)$$, 'P0001', 'ERR_VALIDATION', 'days above pause.max_days rejected');
select throws_ok($$select public.pause_couple(null)$$, 'P0001', 'ERR_VALIDATION', 'null days rejected');
select throws_ok($$select public.resume_couple()$$, 'P0001', 'ERR_NOT_PAUSED', 'resume without a pause');

-- ---------- pause ----------
select set_config('t.p', public.pause_couple(3)::text, true);
select is(current_setting('t.p')::jsonb -> 'couple' ->> 'paused_until', '2026-11-22', 'N days include today: 20, 21, 22');
select tests.reset_role();
select is((select row(starts_on, ends_on, created_by)::text from public.couple_pauses where couple_id = current_setting('t.c')::uuid),
  '(2026-11-20,2026-11-22,' || tests.uid('a') || ')', 'couple_pauses row');
select is((select paused_until from public.couples where id = current_setting('t.c')::uuid), '2026-11-22'::date, 'couples.paused_until set');
select is((select status::text from public.couple_days where couple_id = current_setting('t.c')::uuid and day = '2026-11-20'), 'paused', 'today open -> paused');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'paused'), 1, 'event paused');
select tests.act_as(tests.uid('b'));
select throws_ok($$select public.pause_couple(2)$$, 'P0001', 'ERR_ALREADY_PAUSED', 'only one active pause');

-- check-ins still earn XP and the paused day can complete
select public.submit_checkin(gen_random_uuid(), current_setting('t.g')::uuid, 'honor', null, null);
select tests.act_as(tests.uid('a'));
select public.submit_checkin(gen_random_uuid(), current_setting('t.g')::uuid, 'honor', null, null);
select tests.reset_role();
select is((select status::text from public.couple_days where couple_id = current_setting('t.c')::uuid and day = '2026-11-20'), 'complete', 'check-ins during a break complete the day');
select is((select count(*)::int from public.push_outbox where type = 'partner_checked_in'), 0, 'no engagement pushes during a break');

-- T-GR-008: stays paused until resume; a complete day stays complete after resume
select tests.travel_to('2026-11-21 10:00:00+00');
insert into public.couple_days (couple_id, day, status, closes_at, rescue_ends_at)
select current_setting('t.c')::uuid, '2026-11-21', 'paused', w.closes_at, w.rescue_ends_at
from public.day_window(current_setting('t.c')::uuid, '2026-11-21') w;
select tests.act_as(tests.uid('b'));
select set_config('t.rs', public.resume_couple()::text, true);
select tests.reset_role();
select is(current_setting('t.rs')::jsonb -> 'couple' ->> 'paused_until', null, 'resume: paused_until cleared in the response');
select is((select paused_until from public.couples where id = current_setting('t.c')::uuid), null, 'resume: paused_until cleared');
select is((select ends_on from public.couple_pauses where couple_id = current_setting('t.c')::uuid), '2026-11-20'::date, 'resume: pause ends_on shortened to yesterday');
select is((select status::text from public.couple_days where couple_id = current_setting('t.c')::uuid and day = '2026-11-21'), 'open', 'resume: today goes back to open');
select is((select status::text from public.couple_days where couple_id = current_setting('t.c')::uuid and day = '2026-11-20'), 'complete', 'resume: earlier day untouched');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'resumed'), 1, 'event resumed');
select tests.act_as(tests.uid('b'));
select throws_ok($$select public.resume_couple()$$, 'P0001', 'ERR_NOT_PAUSED', 'resume twice');
select tests.reset_role();

-- same-day pause + resume: the row cannot become empty, so ends_on stays = starts_on
select set_config('t.d', tests.make_couple('d1', 'd2')::text, true);
select tests.act_as(tests.uid('d1'));
select public.pause_couple(5);
select public.resume_couple();
select tests.reset_role();
select is((select row(starts_on, ends_on)::text from public.couple_pauses where couple_id = current_setting('t.d')::uuid), '(2026-11-21,2026-11-21)', 'same-day resume keeps a one-day pause row');

-- ---------- limit: 3 pauses starting in the trailing 90 days ----------
select set_config('t.l', tests.make_couple('l1', 'l2')::text, true);
insert into public.couple_pauses (couple_id, starts_on, ends_on, created_by)
values (current_setting('t.l')::uuid, '2026-08-01', '2026-08-03', tests.uid('l1')),   -- 112 days ago: not counted
       (current_setting('t.l')::uuid, '2026-09-01', '2026-09-03', tests.uid('l1')),
       (current_setting('t.l')::uuid, '2026-10-01', '2026-10-03', tests.uid('l1')),
       (current_setting('t.l')::uuid, '2026-11-01', '2026-11-03', tests.uid('l1'));
select tests.act_as(tests.uid('l1'));
select throws_ok($$select public.pause_couple(2)$$, 'P0001', 'ERR_PAUSE_LIMIT', 'T-GR-055: fourth pause within 90 days is rejected');
select tests.reset_role();
delete from public.couple_pauses where couple_id = current_setting('t.l')::uuid and starts_on = '2026-09-01';
select tests.act_as(tests.uid('l1'));
select lives_ok($$select public.pause_couple(2)$$, 'two earlier pauses + old one: allowed');
select tests.reset_role();

-- pending couple may pause; non-members and anon may not
select set_config('t.q', tests.make_couple('q1')::text, true);
select tests.act_as(tests.uid('q1'));
select lives_ok($$select public.pause_couple(1)$$, 'a pending couple can take a break');
select tests.make_user('UTC', 'x');
select tests.act_as(tests.uid('x'));
select throws_ok($$select public.pause_couple(1)$$, 'P0001', 'ERR_NOT_IN_COUPLE', 'no couple: pause');
select throws_ok($$select public.resume_couple()$$, 'P0001', 'ERR_NOT_IN_COUPLE', 'no couple: resume');
select throws_ok($$select public.archive_couple()$$, 'P0001', 'ERR_NOT_IN_COUPLE', 'no couple: archive');
select tests.act_as_anon();
select throws_ok($$select public.pause_couple(1)$$, '42501', null, 'anon cannot pause');
select tests.reset_role();

-- ---------- archive_couple ----------
select tests.act_as(tests.uid('l1'));
select tests.reset_role();
select set_config('t.o', tests.make_couple('o', 'p')::text, true);
select set_config('t.k', tests.make_couple('k1', 'k2')::text, true);  -- another couple: must not be touched
insert into public.push_outbox (user_id, couple_id, type, engagement, title, body, send_after, sent_at, dedupe_key)
values (tests.uid('o'), current_setting('t.o')::uuid, 'hatched', false, 't', 'b', public.app_now(), null, 'x1'),
       (tests.uid('p'), current_setting('t.o')::uuid, 'nudge', true, 't', 'b', public.app_now(), null, 'x2'),
       (tests.uid('p'), current_setting('t.o')::uuid, 'evolved', false, 't', 'b', public.app_now(), public.app_now(), 'x3'),
       (tests.uid('k1'), current_setting('t.k')::uuid, 'hatched', false, 't', 'b', public.app_now(), null, 'x4');
select tests.act_as(tests.uid('o'));
select is(public.archive_couple() ->> 'ok', 'true', 'archive_couple returns ok');
select tests.reset_role();
select is((select status::text from public.couples where id = current_setting('t.o')::uuid), 'archived', 'status archived');
select isnt((select archived_at from public.couples where id = current_setting('t.o')::uuid), null, 'archived_at set');
select is((select count(*)::int from public.couple_members where couple_id = current_setting('t.o')::uuid and left_at is not null), 2, 'both members left');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.o')::uuid and type = 'retired'), 1, 'event retired');
select is((select array_agg(dedupe_key order by dedupe_key) from public.push_outbox where dedupe_key in ('x1', 'x2', 'x3', 'x4')),
  array['x3', 'x4'], 'unsent pushes of the couple are deleted; sent rows and other couples stay');
select tests.act_as(tests.uid('p'));
select throws_ok($$select public.archive_couple()$$, 'P0001', 'ERR_NOT_IN_COUPLE', 'archiving twice');
select is((select count(*)::int from public.couples where id = current_setting('t.o')::uuid), 1, 'a member keeps read access to the archived couple');
select ok(public.create_couple() is not null, 'after archiving a member can start a new couple');
select tests.reset_role();

-- pending partner_joined push is cancelled too (accept_invite -> archive)
select tests.make_user('UTC', 'i1');
select tests.make_user('UTC', 'i2');
select tests.act_as(tests.uid('i1'));
select set_config('t.code', public.create_couple() -> 'invite' ->> 'code', true);
select tests.act_as(tests.uid('i2'));
select public.accept_invite(current_setting('t.code'));
select tests.act_as(tests.uid('i1'));
select public.archive_couple();
select tests.reset_role();
select is((select count(*)::int from public.push_outbox where user_id = tests.uid('i1') and type = 'partner_joined'), 0, 'pending partner_joined push removed on archive');

select * from finish();
rollback;
