-- get_home_state (docs/05 §2, GR §9 mood, §5 sleepy)
begin;
select plan(47);

select tests.travel_to('2026-11-20 09:12:44+00');  -- Friday; Istanbul 12:12, New York 04:12
select set_config('t.c', tests.make_couple('a', 'b', 'Europe/Istanbul', 'America/New_York')::text, true);
update public.profiles set display_name = 'Ayla', avatar_color = 2 where id = tests.uid('a');
update public.profiles set display_name = 'Sam', avatar_color = 5 where id = tests.uid('b');
update public.creatures set name = 'Mochi', stage = 1, xp = 87 where couple_id = current_setting('t.c')::uuid;
select set_config('t.gs', tests.make_goal(current_setting('t.c')::uuid)::text, true);
select set_config('t.ga', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('a'))::text, true);
select set_config('t.gb', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('b'), 'proof')::text, true);
select set_config('t.gm', tests.make_goal(current_setting('t.c')::uuid, 'shared', null, 'honor', '{1}')::text, true);  -- Monday only
select set_config('t.gx', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('b'), 'honor', '{1}')::text, true);  -- b, Monday only

-- ---------- shape, nothing done yet ----------
select tests.act_as(tests.uid('a'));
select set_config('t.h', public.get_home_state()::text, true);
select is((select array_agg(k order by k) from jsonb_object_keys(current_setting('t.h')::jsonb) k),
  array['config', 'couple', 'creature', 'limits', 'me', 'partner', 'partner_goals_today', 'pending_invite',
        'rescue', 'server_time', 'today', 'unread_nudges'], 'top-level keys follow docs/05 §2');
select is(current_setting('t.h')::jsonb ->> 'server_time', '2026-11-20T09:12:44Z', 'server_time is ISO-8601 UTC (app_now)');
select is(current_setting('t.h')::jsonb -> 'me', jsonb_build_object('id', tests.uid('a'), 'display_name', 'Ayla',
  'timezone', 'Europe/Istanbul', 'avatar_color', 2, 'local_day', '2026-11-20', 'cover_tokens', 2, 'has_plus', false), 'me block');
select is(current_setting('t.h')::jsonb -> 'partner', jsonb_build_object('id', tests.uid('b'), 'display_name', 'Sam',
  'timezone', 'America/New_York', 'avatar_color', 5, 'local_day', '2026-11-20', 'local_time', '04:12'), 'partner block with their local time');
select is(current_setting('t.h')::jsonb #>> '{couple,status}', 'active', 'couple block');
select is(current_setting('t.h')::jsonb #>> '{couple,current_streak}', '0', 'couple streak');
select is(current_setting('t.h')::jsonb -> 'creature', jsonb_build_object('name', 'Mochi', 'species', 'blobby', 'stage', 1, 'xp', 87,
  'state', 'awake', 'mood', 'happy', 'next_stage_xp', 200, 'prev_stage_xp', 50, 'stage_locked_by_plus', false), 'creature block, mood happy');
select is(current_setting('t.h')::jsonb -> 'pending_invite', 'null'::jsonb, 'no pending invite for an active couple');
select is(current_setting('t.h')::jsonb -> 'rescue', 'null'::jsonb, 'no rescue');
select is(current_setting('t.h')::jsonb -> 'unread_nudges', '[]'::jsonb, 'no nudges');
select is(current_setting('t.h')::jsonb #>> '{today,day}', '2026-11-20', 'today.day is my local day');
select is(current_setting('t.h')::jsonb #>> '{today,status}', 'open', 'today without a row reads as open');
select isnt(current_setting('t.h')::jsonb #>> '{today,closes_at}', null, 'today.closes_at is filled even without a row');
select is((select array_agg(g ->> 'id' order by g ->> 'id') from jsonb_array_elements(current_setting('t.h')::jsonb #> '{today,goals}') g),
  (select array_agg(x order by x) from unnest(array[current_setting('t.gs'), current_setting('t.ga')]) x),
  'today.goals = shared + my personal goals scheduled today');
select is((select array_agg(g ->> 'id') from jsonb_array_elements(current_setting('t.h')::jsonb -> 'partner_goals_today') g),
  array[current_setting('t.gb')], 'partner_goals_today = partner personal goals scheduled for the partner');
select is(current_setting('t.h')::jsonb -> 'limits', '{"personal_goals_max":1,"shared_goals_max":1,"personal_used":1,"shared_used":2}'::jsonb, 'limits (free) and usage');
select is(current_setting('t.h')::jsonb #>> '{config,free_max_stage}', '3', 'config.free_max_stage');
select is(jsonb_array_length(current_setting('t.h')::jsonb #> '{config,stage_thresholds}'), 4, 'config.stage_thresholds');

-- ---------- after a check-in and a nudge ----------
select public.submit_checkin('00000000-0000-0000-0000-00000000c001', current_setting('t.gs')::uuid, 'honor', null, null);
select public.send_nudge(current_setting('t.gb')::uuid, 'hug');
select set_config('t.h', public.get_home_state()::text, true);
select is(current_setting('t.h')::jsonb #>> '{today,me_done}', 'true', 'me_done');
select is(current_setting('t.h')::jsonb #>> '{today,partner_done}', 'false', 'partner_done');
select is(current_setting('t.h')::jsonb #>> '{creature,mood}', 'waiting', 'GR §9: exactly one done -> waiting');
select is((select g -> 'my_checkin' from jsonb_array_elements(current_setting('t.h')::jsonb #> '{today,goals}') g where g ->> 'id' = current_setting('t.gs')),
  '{"id":"00000000-0000-0000-0000-00000000c001","xp_awarded":2,"proof_path":null}'::jsonb, 'my_checkin');
select is((select (g ->> 'me_checked_in') || (g ->> 'partner_checked_in') from jsonb_array_elements(current_setting('t.h')::jsonb #> '{today,goals}') g where g ->> 'id' = current_setting('t.gs')),
  'truefalse', 'per-goal flags');
select is((select g -> 'partner_checkin' from jsonb_array_elements(current_setting('t.h')::jsonb #> '{today,goals}') g where g ->> 'id' = current_setting('t.gs')),
  'null'::jsonb, 'partner_checkin null until they check in');
select is((select g ->> 'nudged_today' from jsonb_array_elements(current_setting('t.h')::jsonb -> 'partner_goals_today') g), 'true', 'nudged_today on the partner goal');
select is(current_setting('t.h')::jsonb #>> '{today,status}', 'open', 'today row exists, still open');

-- ---------- partner's view: nudge, celebrating ----------
select tests.act_as(tests.uid('b'));
select set_config('t.h', public.get_home_state()::text, true);
select is(current_setting('t.h')::jsonb #>> '{unread_nudges,0,from_name}', 'Ayla', 'unread nudge with sender name');
select is(current_setting('t.h')::jsonb #>> '{unread_nudges,0,sticker_key}', 'hug', 'unread nudge sticker');
select is(current_setting('t.h')::jsonb #>> '{partner,local_day}', '2026-11-20', 'b sees a local day');
select public.submit_checkin('00000000-0000-0000-0000-00000000c002', current_setting('t.gs')::uuid, 'honor', null, null);
select set_config('t.h', public.get_home_state()::text, true);
select is((select g -> 'partner_checkin' ->> 'id' from jsonb_array_elements(current_setting('t.h')::jsonb #> '{today,goals}') g where g ->> 'id' = current_setting('t.gs')),
  '00000000-0000-0000-0000-00000000c001', 'partner_checkin visible once both are in');
select is(current_setting('t.h')::jsonb #>> '{today,status}', 'complete', 'both checked in: complete');
select is(current_setting('t.h')::jsonb #>> '{creature,mood}', 'celebrating', 'GR §9: complete day -> celebrating');

-- ---------- mood: sleepy, egg ----------
select tests.reset_role();
update public.creatures set state = 'sleepy' where couple_id = current_setting('t.c')::uuid;
select tests.act_as(tests.uid('b'));
select is(public.get_home_state() #>> '{creature,mood}', 'sleepy', 'GR §9: sleepy wins over celebrating');
select tests.reset_role();
update public.creatures set stage = 0, xp = 10 where couple_id = current_setting('t.c')::uuid;
select tests.act_as(tests.uid('b'));
select is(public.get_home_state() #>> '{creature,mood}', 'egg', 'GR §9: stage 0 is egg first');
select is(public.get_home_state() #>> '{creature,prev_stage_xp}', '0', 'egg: prev_stage_xp 0');
select tests.reset_role();

-- ---------- rescue, Plus, locked stage ----------
update public.creatures set state = 'awake', stage = 3, xp = 1900 where couple_id = current_setting('t.c')::uuid;
insert into public.couple_days (couple_id, day, status, done_user_ids, closes_at, rescue_ends_at)
values (current_setting('t.c')::uuid, '2026-11-19', 'partial_rescuable', array[tests.uid('a')], '2026-11-20 08:00+00', '2026-11-21 08:00+00');
select tests.act_as(tests.uid('a'));
select set_config('t.h', public.get_home_state()::text, true);
select is(current_setting('t.h')::jsonb -> 'rescue', jsonb_build_object('day', '2026-11-19', 'rescue_ends_at', '2026-11-21T08:00:00Z', 'who_missed', 'partner'), 'rescue block');
select is(current_setting('t.h')::jsonb #>> '{creature,stage_locked_by_plus}', 'true', 'stage 3 with XP for stage 4 and no Plus: locked');
select is(current_setting('t.h')::jsonb #>> '{creature,next_stage_xp}', '1800', 'next_stage_xp = stage 4 threshold');
select tests.act_as(tests.uid('b'));
select is(public.get_home_state() #>> '{rescue,who_missed}', 'me', 'who_missed from the missing member''s view');
select tests.reset_role();
insert into public.user_entitlements (user_id, plus, expires_at) values (tests.uid('b'), true, '2027-01-01');
select tests.act_as(tests.uid('a'));
select is(public.get_home_state() #>> '{me,has_plus}', 'true', 'has_plus is couple-level (partner has Plus)');
select is(public.get_home_state() #>> '{limits,personal_goals_max}', '3', 'Plus limits');

-- ---------- pending couple and no couple ----------
select tests.reset_role();
select tests.make_user('UTC', 'p');
select tests.act_as(tests.uid('p'));
select is(public.get_home_state() -> 'couple', 'null'::jsonb, 'no couple: couple is null');
select is(public.get_home_state() #>> '{me,local_day}', '2026-11-20', 'no couple: me is still there');
select public.create_couple();
select set_config('t.h', public.get_home_state()::text, true);
select is(current_setting('t.h')::jsonb -> 'partner', 'null'::jsonb, 'pending: partner is null');
select is(length(current_setting('t.h')::jsonb #>> '{pending_invite,code}'), 8, 'pending: invite code');
select ok((current_setting('t.h')::jsonb #>> '{pending_invite,url}') like ('%' || (current_setting('t.h')::jsonb #>> '{pending_invite,code}')), 'pending: invite url ends with code');
select tests.act_as_anon();
select throws_ok($$select public.get_home_state()$$, '42501', null, 'anon cannot call get_home_state');
select tests.reset_role();

select * from finish();
rollback;
