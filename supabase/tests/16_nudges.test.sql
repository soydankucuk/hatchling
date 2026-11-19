-- send_nudge (GR-070, T-GR-016), mark_nudges_read, nudge cap (T-GR-017 side)
begin;
select plan(29);

select tests.travel_to('2026-11-20 10:00:00+00');  -- a Friday (ISO 5)
select set_config('t.c', tests.make_couple('a', 'b')::text, true);
select set_config('t.gs', tests.make_goal(current_setting('t.c')::uuid)::text, true);
select set_config('t.ga', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('a'))::text, true);
select set_config('t.gb', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('b'))::text, true);
select set_config('t.gb2', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('b'))::text, true);
select set_config('t.gb3', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('b'))::text, true);
select set_config('t.gmon', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('b'), 'honor', '{1}')::text, true);
select set_config('t.garch', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('b'))::text, true);
update public.goals set archived_at = public.app_now() where id = current_setting('t.garch')::uuid;
update public.profiles set display_name = 'Ayla' where id = tests.uid('a');

-- ---------- happy path ----------
select tests.act_as(tests.uid('a'));
select set_config('t.r1', public.send_nudge(current_setting('t.gb')::uuid, 'hug')::text, true);
select is(current_setting('t.r1')::jsonb ->> 'push_delivered', 'true', 'nudge: push delivered');
select is(current_setting('t.r1')::jsonb -> 'nudge' ->> 'sticker_key', 'hug', 'nudge: row returned with sticker');
select tests.reset_role();
select is((select row(from_user, to_user, goal_id, local_day)::text from public.nudges),
  '(' || tests.uid('a') || ',' || tests.uid('b') || ',' || current_setting('t.gb') || ',2026-11-20)', 'nudge row: from, to, goal, partner local day');
select is((select row(user_id, type, engagement)::text from public.push_outbox where type = 'nudge'),
  '(' || tests.uid('b') || ',nudge,t)', 'push nudge to the partner, engagement class');
select is((select couple_id from public.push_outbox where type = 'nudge'), current_setting('t.c')::uuid, 'push is tied to the couple');
select is((select body from public.push_outbox where type = 'nudge') like '%Ayla%', true, 'push body names the sender');

-- ---------- T-GR-016 and other rules ----------
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.send_nudge(current_setting('t.gb')::uuid, 'cheer')$$, 'P0001', 'ERR_NUDGE_LIMIT',
  'T-GR-016: second nudge on the same goal and day raises ERR_NUDGE_LIMIT');
select throws_ok($$select public.send_nudge(current_setting('t.ga')::uuid, 'cheer')$$, 'P0001', 'ERR_FORBIDDEN', 'cannot nudge my own personal goal');
select throws_ok($$select public.send_nudge(current_setting('t.gs')::uuid, 'wave')$$, 'P0001', 'ERR_VALIDATION', 'unknown sticker key');
select throws_ok($$select public.send_nudge(null, 'hug')$$, 'P0001', 'ERR_VALIDATION', 'null goal');
select throws_ok($$select public.send_nudge(gen_random_uuid(), 'hug')$$, 'P0001', 'ERR_GOAL_NOT_FOUND', 'unknown goal');
select throws_ok($$select public.send_nudge(current_setting('t.garch')::uuid, 'hug')$$, 'P0001', 'ERR_GOAL_NOT_FOUND', 'archived goal');
select throws_ok($$select public.send_nudge(current_setting('t.gmon')::uuid, 'hug')$$, 'P0001', 'ERR_GOAL_NOT_SCHEDULED', 'goal not scheduled on the partner weekday');

-- a shared goal the partner already did cannot be nudged
select tests.act_as(tests.uid('b'));
select public.submit_checkin(gen_random_uuid(), current_setting('t.gs')::uuid, 'honor', null, null);
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.send_nudge(current_setting('t.gs')::uuid, 'hug')$$, 'P0001', 'ERR_VALIDATION', 'partner already completed this goal today');

-- ---------- push cap: nudge row stays, push_delivered false ----------
select tests.act_as(tests.uid('a'));
select is(public.send_nudge(current_setting('t.gb2')::uuid, 'miss_you') ->> 'push_delivered', 'true', 'second engagement push of the day goes out');
select is(public.send_nudge(current_setting('t.gb3')::uuid, 'proud') ->> 'push_delivered', 'false', 'T-GR-017: third engagement push is dropped, push_delivered=false');
select tests.reset_role();
select is((select count(*)::int from public.nudges where to_user = tests.uid('b')), 3, 'the dropped-push nudge is still saved');
select is((select count(*)::int from public.push_outbox where type = 'nudge'), 2, 'only two nudge pushes exist');

-- ---------- mark_nudges_read ----------
select tests.act_as(tests.uid('a'));
select public.mark_nudges_read();
select tests.reset_role();
select is((select count(*)::int from public.nudges where read_at is not null), 0, 'a has nothing received: partner nudges stay unread');
select tests.act_as(tests.uid('b'));
select is(public.mark_nudges_read() ->> 'ok', 'true', 'mark_nudges_read returns ok');
select tests.reset_role();
select is((select count(*)::int from public.nudges where to_user = tests.uid('b') and read_at is not null), 3, 'b: all received nudges are read');
select tests.act_as(tests.uid('b'));
select lives_ok($$select public.mark_nudges_read()$$, 'repeat call is harmless');
select tests.reset_role();

-- ---------- RLS and privileges ----------
select tests.act_as(tests.uid('b'));
select throws_ok($$insert into public.nudges (couple_id, from_user, to_user, goal_id, sticker_key, local_day)
  values (current_setting('t.c')::uuid, tests.uid('b'), tests.uid('a'), current_setting('t.gs')::uuid, 'hug', '2026-11-20')$$,
  '42501', null, 'direct INSERT into nudges is denied');
select tests.reset_role();
select tests.make_user('UTC', 'x');
select tests.act_as(tests.uid('x'));
select is((select count(*)::int from public.nudges), 0, 'an outsider sees no nudges');
select throws_ok($$select public.send_nudge(current_setting('t.gb')::uuid, 'hug')$$, 'P0001', 'ERR_NOT_IN_COUPLE', 'no couple: ERR_NOT_IN_COUPLE');
select tests.act_as_anon();
select throws_ok($$select public.send_nudge(gen_random_uuid(), 'hug')$$, '42501', null, 'anon cannot call send_nudge');
select tests.reset_role();

-- ---------- pause / not active ----------
select set_config('t.p', tests.make_couple('p1', 'p2')::text, true);
select set_config('t.pg', tests.make_goal(current_setting('t.p')::uuid, 'personal', tests.uid('p2'))::text, true);
update public.couples set paused_until = '2026-11-21' where id = current_setting('t.p')::uuid;
select tests.act_as(tests.uid('p1'));
select throws_ok($$select public.send_nudge(current_setting('t.pg')::uuid, 'hug')$$, 'P0001', 'ERR_COUPLE_NOT_ACTIVE', 'no nudges during a break');
select tests.reset_role();
select set_config('t.q', tests.make_couple('q1')::text, true);
select set_config('t.qg', tests.make_goal(current_setting('t.q')::uuid)::text, true);
select tests.act_as(tests.uid('q1'));
select throws_ok($$select public.send_nudge(current_setting('t.qg')::uuid, 'hug')$$, 'P0001', 'ERR_COUPLE_NOT_ACTIVE', 'no nudges in a pending couple');
select tests.reset_role();

-- ---------- partner's own local day (Auckland is already Nov 21) ----------
select tests.travel_to('2026-11-20 12:00:00+00');
select set_config('t.n', tests.make_couple('n1', 'n2', 'UTC', 'Pacific/Auckland')::text, true);
select set_config('t.ng', tests.make_goal(current_setting('t.n')::uuid)::text, true);
select tests.act_as(tests.uid('n1'));
select public.send_nudge(current_setting('t.ng')::uuid, 'cheer');
select tests.reset_role();
select is((select local_day from public.nudges where from_user = tests.uid('n1')), '2026-11-21'::date, 'nudge day = the recipient''s local day');

select * from finish();
rollback;
