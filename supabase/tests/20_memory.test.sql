-- get_memory, get_memory_for_couple, list_past_couples (docs/05 §1.17, §1.18)
begin;
select plan(27);

select tests.travel_to('2026-11-20 10:00:00+00');
select set_config('t.c', tests.make_couple('a', 'b')::text, true);
select set_config('t.g', tests.make_goal(current_setting('t.c')::uuid)::text, true);
select set_config('t.g2', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('a'), 'proof')::text, true);
update public.goals set title = 'Run', emoji = 'R' where id = current_setting('t.g2')::uuid;
update public.couple_members set joined_at = '2026-11-01 00:00+00' where user_id = tests.uid('a');
update public.couple_members set joined_at = '2026-11-12 10:30+00' where user_id = tests.uid('b');
insert into public.couple_events (id, couple_id, type, day, created_at) values
  ('00000000-0000-0000-0000-0000000000e1', current_setting('t.c')::uuid, 'hatched', null, '2026-11-10 10:00+00'),
  ('00000000-0000-0000-0000-0000000000e2', current_setting('t.c')::uuid, 'day_complete', '2026-11-11', '2026-11-11 10:00+00'),
  ('00000000-0000-0000-0000-0000000000e3', current_setting('t.c')::uuid, 'woke_up', '2026-11-12', '2026-11-12 10:00+00'),
  ('00000000-0000-0000-0000-0000000000e4', current_setting('t.c')::uuid, 'day_complete', '2026-11-12', '2026-11-12 10:00+00');
insert into public.goal_checkins (id, goal_id, couple_id, user_id, local_day, verification, proof_path, note, created_at) values
  ('00000000-0000-0000-0000-0000000000c1', current_setting('t.g2')::uuid, current_setting('t.c')::uuid, tests.uid('a'), '2026-11-12', 'proof',
   current_setting('t.c') || '/' || tests.uid('a') || '/00000000-0000-0000-0000-0000000000c1.jpg', 'sweaty', '2026-11-12 11:00+00'),
  ('00000000-0000-0000-0000-0000000000c2', current_setting('t.g')::uuid, current_setting('t.c')::uuid, tests.uid('a'), '2026-11-12', 'honor', null, null, '2026-11-12 12:00+00'),
  ('00000000-0000-0000-0000-0000000000c3', current_setting('t.g')::uuid, current_setting('t.c')::uuid, tests.uid('b'), '2026-11-13', 'proof',
   current_setting('t.c') || '/' || tests.uid('b') || '/00000000-0000-0000-0000-0000000000c3.jpg', null, '2026-11-13 09:00+00');

-- ---------- first page ----------
select tests.act_as(tests.uid('a'));
select set_config('t.p1', public.get_memory(null, 2)::text, true);
select is((select array_agg(i ->> 'id') from jsonb_array_elements(current_setting('t.p1')::jsonb -> 'items') i),
  array['00000000-0000-0000-0000-0000000000c3', '00000000-0000-0000-0000-0000000000c1'], 'newest first; honor check-ins are not memories');
select is(current_setting('t.p1')::jsonb #>> '{items,1,kind}', 'proof', 'proof item kind');
select is(current_setting('t.p1')::jsonb #> '{items,1,checkin}',
  jsonb_build_object('goal_title', 'Run', 'emoji', 'R', 'user_id', tests.uid('a'),
    'proof_path', current_setting('t.c') || '/' || tests.uid('a') || '/00000000-0000-0000-0000-0000000000c1.jpg', 'note', 'sweaty'), 'proof item shape');
select is(current_setting('t.p1')::jsonb #>> '{items,1,day}', '2026-11-12', 'proof item day = local_day');
select is((current_setting('t.p1')::jsonb ->> 'next_cursor')::timestamptz, '2026-11-12 11:00:00+00'::timestamptz, 'next_cursor = created_at of the last item');

-- ---------- pagination: timestamp cursor, ties are never split ----------
select set_config('t.p2', public.get_memory((current_setting('t.p1')::jsonb ->> 'next_cursor')::timestamptz, 1)::text, true);
select is((select array_agg(i ->> 'id' order by i ->> 'id') from jsonb_array_elements(current_setting('t.p2')::jsonb -> 'items') i),
  array['00000000-0000-0000-0000-0000000000e3', '00000000-0000-0000-0000-0000000000e4'], 'items with the same created_at come together, even beyond the limit');
select is(current_setting('t.p2')::jsonb #>> '{items,0,kind}', 'event', 'event item kind');
select is(current_setting('t.p2')::jsonb #>> '{items,0,event_type}' in ('woke_up', 'day_complete'), true, 'event_type present');
select is(current_setting('t.p2')::jsonb #> '{items,0,payload}', '{}'::jsonb, 'event payload present');
select set_config('t.p3', public.get_memory((current_setting('t.p2')::jsonb ->> 'next_cursor')::timestamptz, 30)::text, true);
select is((select array_agg(i ->> 'id') from jsonb_array_elements(current_setting('t.p3')::jsonb -> 'items') i),
  array['00000000-0000-0000-0000-0000000000e2', '00000000-0000-0000-0000-0000000000e1'], 'last page');
select is(current_setting('t.p3')::jsonb -> 'next_cursor', 'null'::jsonb, 'no cursor on the last page');
select is(jsonb_array_length(public.get_memory() -> 'items'), 6, 'defaults: all six items in one page');
select throws_ok($$select public.get_memory(null, 0)$$, 'P0001', 'ERR_VALIDATION', 'limit 0 rejected');
select throws_ok($$select public.get_memory(null, 101)$$, 'P0001', 'ERR_VALIDATION', 'limit above 100 rejected');

-- ---------- RLS: a later-joining partner (T-GR-019) ----------
select tests.act_as(tests.uid('b'));
select is((select array_agg(i ->> 'id') from jsonb_array_elements(public.get_memory() -> 'items') i),
  array['00000000-0000-0000-0000-0000000000c3', '00000000-0000-0000-0000-0000000000c1'],
  'b sees only what happened after joining (a''s proof at 11:00 yes, events before 10:30 no)');

-- ---------- outsiders ----------
select tests.make_user('UTC', 'x');
select tests.act_as(tests.uid('x'));
select throws_ok($$select public.get_memory()$$, 'P0001', 'ERR_NOT_IN_COUPLE', 'no couple: get_memory');
select throws_ok($$select public.get_memory_for_couple(current_setting('t.c')::uuid)$$, 'P0001', 'ERR_FORBIDDEN', 'non-member cannot read another couple');
select throws_ok($$select public.get_memory_for_couple(gen_random_uuid())$$, 'P0001', 'ERR_FORBIDDEN', 'unknown couple looks the same');
select throws_ok($$select public.get_memory_for_couple(null)$$, 'P0001', 'ERR_VALIDATION', 'null couple');
select is(public.list_past_couples(), '[]'::jsonb, 'no past couples: empty array');
select tests.act_as_anon();
select throws_ok($$select public.get_memory()$$, '42501', null, 'anon cannot read memory');
select throws_ok($$select public.list_past_couples()$$, '42501', null, 'anon cannot list past couples');
select tests.reset_role();

-- ---------- archived couple ----------
update public.creatures set name = 'Mochi', stage = 2 where couple_id = current_setting('t.c')::uuid;
update public.couples set best_streak = 9 where id = current_setting('t.c')::uuid;
select tests.act_as(tests.uid('a'));
select public.archive_couple();
select throws_ok($$select public.get_memory()$$, 'P0001', 'ERR_NOT_IN_COUPLE', 'archived: get_memory has no current couple');
select is(jsonb_array_length(public.get_memory_for_couple(current_setting('t.c')::uuid, null, 30) -> 'items'), 7,
  'archived: get_memory_for_couple still works for a former member (6 + retired event)');
select is((public.list_past_couples() -> 0) - 'archived_at', jsonb_build_object('couple_id', current_setting('t.c'),
  'creature', jsonb_build_object('name', 'Mochi', 'stage', 2), 'best_streak', 9), 'list_past_couples shape');
select isnt((public.list_past_couples() -> 0) ->> 'archived_at', null, 'archived_at present');
select tests.act_as(tests.uid('b'));
select is(jsonb_array_length(public.list_past_couples()), 1, 'the partner sees it too');

select * from finish();
rollback;
