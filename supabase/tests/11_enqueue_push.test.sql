-- enqueue_push (docs/05 §1.20; GR-080..084, T-GR-017) + internal function privileges
begin;
select plan(33);

select has_function('public', 'enqueue_push', 'enqueue_push exists');
select has_function('public', 'recompute_streak', array['uuid'], 'recompute_streak exists');
select has_function('public', 'apply_stage_logic', array['uuid'], 'apply_stage_logic exists');
select ok(not has_function_privilege('authenticated', 'public.recompute_streak(uuid)', 'EXECUTE'), 'recompute_streak is not granted to authenticated');
select ok(not has_function_privilege('authenticated', 'public.apply_stage_logic(uuid)', 'EXECUTE'), 'apply_stage_logic is not granted to authenticated');
select ok(not has_function_privilege('authenticated',
  'public.enqueue_push(uuid, uuid, text, text, text, jsonb, text, text)', 'EXECUTE'), 'enqueue_push is not granted to authenticated');
select ok(not has_function_privilege('anon',
  'public.enqueue_push(uuid, uuid, text, text, text, jsonb, text, text)', 'EXECUTE'), 'enqueue_push is not granted to anon');

-- Istanbul (UTC+3): 10:00Z = 13:00 local
select tests.travel_to('2026-11-20 10:00:00+00');
select tests.make_user('Europe/Istanbul', 'u1');
select tests.make_user('Europe/Istanbul', 'u2');
select tests.make_user('Europe/Istanbul', 'u3');
select tests.make_user('Europe/Istanbul', 'u4');

-- plain engagement push: row fields
select is(public.enqueue_push(tests.uid('u1'), null, 'partner_checked_in', 'T', 'B', '{"a":1}', 'partner:2026-11-20', 'k1'),
          true, 'engagement push is enqueued');
select is((select row(engagement, send_after, local_day, collapse_id, payload ->> 'a')::text from public.push_outbox where dedupe_key = 'k1'),
          '(t,"2026-11-20 10:00:00+00",2026-11-20,partner:2026-11-20,1)', 'row: engagement, send_after now, local_day, collapse, payload');

-- dedupe
select is(public.enqueue_push(tests.uid('u1'), null, 'partner_checked_in', 'T', 'B', '{}', null, 'k1'),
          false, 'same dedupe key is dropped');
select is((select count(*)::int from public.push_outbox where dedupe_key = 'k1'), 1, 'dedupe: still one row');

-- cap: 2 engagement per local day, third dropped (T-GR-017)
select is(public.enqueue_push(tests.uid('u1'), null, 'nudge', 'T', 'B', '{}', null, 'k2'), true, 'second engagement push ok');
select is(public.enqueue_push(tests.uid('u1'), null, 'morning_reminder', 'T', 'B', '{}', null, 'k3'), false, 'T-GR-017: third engagement push is dropped');
select is((select count(*)::int from public.push_outbox where user_id = tests.uid('u1') and engagement), 2, 'cap: two rows only');

-- milestones bypass the engagement cap but have their own cap of 2
select is(public.enqueue_push(tests.uid('u1'), null, 'hatched', 'T', 'B', '{}', null, 'm1'), true, 'milestone passes the engagement cap');
select is(public.enqueue_push(tests.uid('u1'), null, 'evolved', 'T', 'B', '{}', null, 'm2'), true, 'second milestone ok');
select is(public.enqueue_push(tests.uid('u1'), null, 'fell_asleep', 'T', 'B', '{}', null, 'm3'), false, 'third milestone of the day is dropped');
select is((select engagement from public.push_outbox where dedupe_key = 'm1'), false, 'milestone rows are not engagement');

-- the cap is per local day: the next local day is free again
select tests.travel_to('2026-11-21 10:00:00+00');
select is(public.enqueue_push(tests.uid('u1'), null, 'nudge', 'T', 'B', '{}', null, 'k4'), true, 'next local day: cap resets');

-- quiet hours: 23:30 local -> 07:00 next local day (04:00Z)
select tests.travel_to('2026-11-20 20:30:00+00');
select public.enqueue_push(tests.uid('u2'), null, 'partner_checked_in', 'T', 'B', '{}', null, 'q1');
select is((select send_after from public.push_outbox where dedupe_key = 'q1'), '2026-11-21 04:00:00+00'::timestamptz, 'quiet hours (23:30): scheduled 07:00 next day');
select is((select local_day from public.push_outbox where dedupe_key = 'q1'), '2026-11-21'::date, 'quiet hours: local_day is the delivery day');
-- 03:00 local (00:00Z) -> 07:00 same local day
select tests.travel_to('2026-11-21 00:00:00+00');
select public.enqueue_push(tests.uid('u2'), null, 'hatched', 'T', 'B', '{}', null, 'q2');
select is((select send_after from public.push_outbox where dedupe_key = 'q2'), '2026-11-21 04:00:00+00'::timestamptz, 'quiet hours (03:00): scheduled 07:00 same day');
-- boundaries: 22:00 is quiet, 07:00 is not
select tests.travel_to('2026-11-21 19:00:00+00');
select public.enqueue_push(tests.uid('u3'), null, 'hatched', 'T', 'B', '{}', null, 'q3');
select is((select send_after from public.push_outbox where dedupe_key = 'q3'), '2026-11-22 04:00:00+00'::timestamptz, '22:00 sharp is quiet');
select tests.travel_to('2026-11-21 04:00:00+00');
select public.enqueue_push(tests.uid('u4'), null, 'hatched', 'T', 'B', '{}', null, 'q4');
select is((select send_after from public.push_outbox where dedupe_key = 'q4'), '2026-11-21 04:00:00+00'::timestamptz, '07:00 sharp is not quiet');

-- opt-outs (GR-083): nudges and milestones always allowed
select tests.make_user('UTC', 'o1');
select tests.travel_to('2026-11-20 10:00:00+00');
update public.profiles set notif_partner_enabled = false, notif_morning_enabled = false where id = tests.uid('o1');
select is(public.enqueue_push(tests.uid('o1'), null, 'partner_checked_in', 'T', 'B', '{}', null, 'o-p'), false, 'opt-out: partner_checked_in dropped');
select is(public.enqueue_push(tests.uid('o1'), null, 'morning_reminder', 'T', 'B', '{}', null, 'o-m'), false, 'opt-out: morning_reminder dropped');
select is(public.enqueue_push(tests.uid('o1'), null, 'nudge', 'T', 'B', '{}', null, 'o-n'), true, 'opt-out does not block nudges');

-- silent refresh: no cap, no quiet hours, one per recipient per minute
select tests.make_user('UTC', 'r1');
select tests.travel_to('2026-11-20 23:30:10+00');
select is(public.enqueue_push(tests.uid('r1'), null, 'refresh', '', '', '{}', null, null), true, 'refresh in quiet hours is enqueued');
select is((select send_after from public.push_outbox where user_id = tests.uid('r1')), '2026-11-20 23:30:10+00'::timestamptz, 'refresh is never delayed');
select is(public.enqueue_push(tests.uid('r1'), null, 'refresh', '', '', '{}', null, null), false, 'refresh: second one in the same minute is dropped');

-- paused couple: engagement dropped, milestone allowed (GR-055)
select tests.make_couple('p1', 'p2');
update public.couples set paused_until = '2026-11-25' where id = (select couple_id from public.couple_members where user_id = tests.uid('p1'));
select is(public.enqueue_push(tests.uid('p1'),
          (select couple_id from public.couple_members where user_id = tests.uid('p1')), 'nudge', 'T', 'B', '{}', null, 'pz1'),
          false, 'paused couple: engagement push dropped');
select is(public.enqueue_push(tests.uid('p1'),
          (select couple_id from public.couple_members where user_id = tests.uid('p1')), 'evolved', 'T', 'B', '{}', null, 'pz2'),
          true, 'paused couple: milestone push allowed');

select throws_ok($$select public.enqueue_push(tests.uid('u1'), null, 'bogus', 'T', 'B', '{}', null, 'x')$$, 'P0001', 'ERR_VALIDATION', 'unknown push type is rejected');

select * from finish();
rollback;
