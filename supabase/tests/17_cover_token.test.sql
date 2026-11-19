-- use_cover_token (GR-032, T-GR-004)
begin;
select plan(21);

select tests.travel_to('2026-11-20 10:00:00+00');
select set_config('t.c', tests.make_couple('a', 'b')::text, true);
-- 11-17, 11-18 complete; 11-19: only a checked in and the window closed -> partial_rescuable (rescue open until 11-21 03:00)
insert into public.couple_days (couple_id, day, status, done_user_ids, closes_at, rescue_ends_at)
select current_setting('t.c')::uuid, v.d::date, v.st::public.day_status, v.done, '2026-11-20 03:00+00', '2026-11-21 03:00+00'
from (values ('2026-11-17', 'complete', array[tests.uid('a'), tests.uid('b')]),
             ('2026-11-18', 'complete', array[tests.uid('a'), tests.uid('b')]),
             ('2026-11-19', 'partial_rescuable', array[tests.uid('a')])) v(d, st, done);
update public.creatures set state = 'sleepy', xp = 100 where couple_id = current_setting('t.c')::uuid;

-- who may cover
select tests.act_as(tests.uid('b'));
select throws_ok($$select public.use_cover_token('2026-11-19')$$, 'P0001', 'ERR_CANNOT_COVER_SELF', 'the member who did not check in cannot cover');
select throws_ok($$select public.use_cover_token(null)$$, 'P0001', 'ERR_VALIDATION', 'null day');
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.use_cover_token('2026-11-18')$$, 'P0001', 'ERR_NOT_RESCUABLE', 'a complete day is not rescuable');
select throws_ok($$select public.use_cover_token('2030-01-01')$$, 'P0001', 'ERR_NOT_RESCUABLE', 'no row for that day: not rescuable');

-- T-GR-004
select set_config('t.r', public.use_cover_token('2026-11-19')::text, true);
select tests.reset_role();
select is(current_setting('t.r')::jsonb ->> 'tokens_left', '1', 'T-GR-004: response tokens_left = 1');
select is(current_setting('t.r')::jsonb -> 'day' ->> 'status', 'covered', 'response day is covered');
select is((select row(status, covered_by)::text from public.couple_days where couple_id = current_setting('t.c')::uuid and day = '2026-11-19'),
  '(covered,' || tests.uid('a') || ')', 'day covered by a');
select is((select cover_tokens from public.couple_members where user_id = tests.uid('a')), 1, 'a tokens 2 -> 1');
select is((select cover_tokens from public.couple_members where user_id = tests.uid('b')), 2, 'b tokens unchanged');
select is((select row(current_streak, best_streak)::text from public.couples where id = current_setting('t.c')::uuid), '(3,3)', 'covered day counts for the streak');
select is((select state::text from public.creatures where couple_id = current_setting('t.c')::uuid), 'awake', 'sleepy creature wakes');
select is((select count(*)::int from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'woke_up'), 1, 'event woke_up');
select is((select row(count(*), min(payload ->> 'by'))::text from public.couple_events where couple_id = current_setting('t.c')::uuid and type = 'covered'),
  '(1,' || tests.uid('a') || ')', 'event covered names the caller');
select is((select xp from public.creatures where couple_id = current_setting('t.c')::uuid), 100, 'no XP bonus for a covered day');
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.use_cover_token('2026-11-19')$$, 'P0001', 'ERR_NOT_RESCUABLE', 'covering twice is rejected');
select tests.reset_role();

-- no tokens
insert into public.couple_days (couple_id, day, status, done_user_ids, closes_at, rescue_ends_at)
values (current_setting('t.c')::uuid, '2026-11-16', 'partial_rescuable', array[tests.uid('b')], '2026-11-20 03:00+00', '2026-11-21 03:00+00');
update public.couple_members set cover_tokens = 0 where user_id = tests.uid('b');
select tests.act_as(tests.uid('b'));
select throws_ok($$select public.use_cover_token('2026-11-16')$$, 'P0001', 'ERR_NO_COVER_TOKENS', 'no tokens left');
select tests.reset_role();

-- rescue window already over (processor not run yet) and missed days
insert into public.couple_days (couple_id, day, status, done_user_ids, closes_at, rescue_ends_at)
values (current_setting('t.c')::uuid, '2026-11-15', 'partial_rescuable', array[tests.uid('a')], '2026-11-19 03:00+00', '2026-11-20 03:00+00'),
       (current_setting('t.c')::uuid, '2026-11-14', 'missed', array[tests.uid('a')], '2026-11-18 03:00+00', '2026-11-19 03:00+00');
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.use_cover_token('2026-11-15')$$, 'P0001', 'ERR_NOT_RESCUABLE', 'rescue window passed: not rescuable');
select throws_ok($$select public.use_cover_token('2026-11-14')$$, 'P0001', 'ERR_NOT_RESCUABLE', 'missed day cannot be covered');
select tests.reset_role();

-- couple must be active; membership; privileges
select set_config('t.s', tests.make_couple('s1')::text, true);
insert into public.couple_days (couple_id, day, status, done_user_ids, closes_at, rescue_ends_at)
values (current_setting('t.s')::uuid, '2026-11-19', 'partial_rescuable', array[tests.uid('s1')], '2026-11-20 03:00+00', '2026-11-21 03:00+00');
select tests.act_as(tests.uid('s1'));
select throws_ok($$select public.use_cover_token('2026-11-19')$$, 'P0001', 'ERR_COUPLE_NOT_ACTIVE', 'only an active couple can cover');
select tests.make_user('UTC', 'x');
select tests.act_as(tests.uid('x'));
select throws_ok($$select public.use_cover_token('2026-11-19')$$, 'P0001', 'ERR_NOT_IN_COUPLE', 'no couple');
select tests.act_as_anon();
select throws_ok($$select public.use_cover_token('2026-11-19')$$, '42501', null, 'anon cannot call use_cover_token');
select tests.reset_role();

select * from finish();
rollback;
