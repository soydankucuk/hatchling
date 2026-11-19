-- submit_checkin: error paths, proof rules (Sinan), idempotency (GR-063, GR-064; docs/05 §1.9)
begin;
select plan(31);

select has_function('public', 'submit_checkin',
  array['uuid', 'uuid', 'verification_kind', 'text', 'text', 'boolean'], 'submit_checkin exists');

-- Friday 2026-11-20 10:00Z, everyone in UTC
select tests.travel_to('2026-11-20 10:00:00+00');
select set_config('t.c', tests.make_couple('a', 'b')::text, true);
select set_config('t.gs', tests.make_goal(current_setting('t.c')::uuid, 'shared')::text, true);
select set_config('t.ga', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('a'))::text, true);
select set_config('t.gb', tests.make_goal(current_setting('t.c')::uuid, 'personal', tests.uid('b'))::text, true);
select set_config('t.gp', tests.make_goal(current_setting('t.c')::uuid, 'shared', null, 'proof')::text, true);
select set_config('t.gm', tests.make_goal(current_setting('t.c')::uuid, 'shared', null, 'honor', '{1}')::text, true);
select set_config('t.gx', tests.make_goal(current_setting('t.c')::uuid)::text, true);
update public.goals set archived_at = public.app_now() where id = current_setting('t.gx')::uuid;
-- another couple's goal and a user without a couple
select set_config('t.other', tests.make_couple('x', 'y')::text, true);
select set_config('t.gf', tests.make_goal(current_setting('t.other')::uuid)::text, true);
select tests.make_user('UTC', 'nobody');

-- unauthenticated
select tests.act_as_anon();
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gs')::uuid, 'honor', null, null)$$,
  '42501', null, 'anon cannot call submit_checkin');
select tests.reset_role();
select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gs')::uuid, 'honor', null, null)$$,
  '28000', 'ERR_UNAUTHENTICATED', 'no uid -> ERR_UNAUTHENTICATED');

select tests.act_as(tests.uid('nobody'));
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gs')::uuid, 'honor', null, null)$$,
  'P0001', 'ERR_NOT_IN_COUPLE', 'no couple -> ERR_NOT_IN_COUPLE');

select tests.act_as(tests.uid('a'));
select throws_ok($$select public.submit_checkin(null, current_setting('t.gs')::uuid, 'honor', null, null)$$,
  'P0001', 'ERR_VALIDATION', 'null checkin id -> ERR_VALIDATION');
select throws_ok($$select public.submit_checkin(gen_random_uuid(), null, 'honor', null, null)$$,
  'P0001', 'ERR_VALIDATION', 'null goal id -> ERR_VALIDATION');
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gs')::uuid, 'honor', null, repeat('x', 141))$$,
  'P0001', 'ERR_VALIDATION', 'note longer than 140 -> ERR_VALIDATION');
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gf')::uuid, 'honor', null, null)$$,
  'P0001', 'ERR_GOAL_NOT_FOUND', 'goal of another couple -> ERR_GOAL_NOT_FOUND');
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gx')::uuid, 'honor', null, null)$$,
  'P0001', 'ERR_GOAL_NOT_FOUND', 'archived goal -> ERR_GOAL_NOT_FOUND');
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gm')::uuid, 'honor', null, null)$$,
  'P0001', 'ERR_GOAL_NOT_SCHEDULED', 'goal not scheduled on a Friday -> ERR_GOAL_NOT_SCHEDULED');
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gb')::uuid, 'honor', null, null)$$,
  'P0001', 'ERR_FORBIDDEN', 'partner personal goal -> ERR_FORBIDDEN');

-- verification must equal the goal's (no downgrade, no upgrade)
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gp')::uuid, 'honor', null, null)$$,
  'P0001', 'ERR_VALIDATION', 'proof goal submitted as honor -> ERR_VALIDATION');
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gs')::uuid, 'proof',
  current_setting('t.c') || '/' || tests.uid('a') || '/00000000-0000-0000-0000-00000000f001.jpg', null)$$,
  'P0001', 'ERR_VALIDATION', 'honor goal submitted as proof -> ERR_VALIDATION');
select throws_ok($$select public.submit_checkin('00000000-0000-0000-0000-00000000f002', current_setting('t.gs')::uuid, 'honor',
  'x.jpg', null)$$, 'P0001', 'ERR_VALIDATION', 'honor with a proof path -> ERR_VALIDATION');

-- proof path rules (Sinan): exactly couple_id/caller/checkin_id.jpg and the object must exist
select throws_ok($$select public.submit_checkin('00000000-0000-0000-0000-00000000f010', current_setting('t.gp')::uuid, 'proof', null, null)$$,
  'P0001', 'ERR_PROOF_MISSING', 'proof without a path -> ERR_PROOF_MISSING');
select tests.reset_role();
insert into storage.objects (bucket_id, name, owner) values
  ('proofs', current_setting('t.c') || '/' || tests.uid('b') || '/00000000-0000-0000-0000-00000000f011.jpg', tests.uid('b')),
  ('proofs', current_setting('t.c') || '/' || tests.uid('a') || '/00000000-0000-0000-0000-00000000f099.jpg', tests.uid('a'));
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.submit_checkin('00000000-0000-0000-0000-00000000f011', current_setting('t.gp')::uuid, 'proof',
  current_setting('t.c') || '/' || tests.uid('b') || '/00000000-0000-0000-0000-00000000f011.jpg', null)$$,
  'P0001', 'ERR_VALIDATION', 'path in the partner folder (existing photo) -> rejected');
select throws_ok($$select public.submit_checkin('00000000-0000-0000-0000-00000000f012', current_setting('t.gp')::uuid, 'proof',
  current_setting('t.c') || '/' || tests.uid('a') || '/00000000-0000-0000-0000-00000000f099.jpg', null)$$,
  'P0001', 'ERR_VALIDATION', 'path with another checkin id (existing photo) -> rejected');
select throws_ok($$select public.submit_checkin('00000000-0000-0000-0000-00000000f013', current_setting('t.gp')::uuid, 'proof',
  current_setting('t.other') || '/' || tests.uid('a') || '/00000000-0000-0000-0000-00000000f013.jpg', null)$$,
  'P0001', 'ERR_VALIDATION', 'path in another couple folder -> rejected');
select throws_ok($$select public.submit_checkin('00000000-0000-0000-0000-00000000f014', current_setting('t.gp')::uuid, 'proof',
  current_setting('t.c') || '/' || tests.uid('a') || '/00000000-0000-0000-0000-00000000f014.png', null)$$,
  'P0001', 'ERR_VALIDATION', 'wrong extension -> rejected');
select throws_ok($$select public.submit_checkin('00000000-0000-0000-0000-00000000f015', current_setting('t.gp')::uuid, 'proof',
  current_setting('t.c') || '/' || tests.uid('a') || '/00000000-0000-0000-0000-00000000f015.jpg', null)$$,
  'P0001', 'ERR_PROOF_MISSING', 'right path but no storage object -> ERR_PROOF_MISSING');
select tests.reset_role();
insert into storage.objects (bucket_id, name, owner) values
  ('proofs', current_setting('t.c') || '/' || tests.uid('a') || '/00000000-0000-0000-0000-00000000f015.jpg', tests.uid('a'));
select tests.act_as(tests.uid('a'));
select is(public.submit_checkin('00000000-0000-0000-0000-00000000f015', current_setting('t.gp')::uuid, 'proof',
  current_setting('t.c') || '/' || tests.uid('a') || '/00000000-0000-0000-0000-00000000f015.jpg', null) -> 'checkin' ->> 'verification',
  'proof', 'right path and existing object -> accepted');
select tests.reset_role();
select is((select xp_awarded from public.goal_checkins where id = '00000000-0000-0000-0000-00000000f015'),
  (public.game_rules() -> 'xp' ->> 'proof')::int, 'proof check-in earns proof XP');

-- idempotency (GR-064)
select tests.act_as(tests.uid('a'));
select set_config('t.first', public.submit_checkin('00000000-0000-0000-0000-00000000e001', current_setting('t.gs')::uuid, 'honor', null, 'hi')::text, true);
select set_config('t.second', public.submit_checkin('00000000-0000-0000-0000-00000000e001', current_setting('t.gs')::uuid, 'honor', null, 'hi')::text, true);
select is(current_setting('t.second')::jsonb -> 'checkin' ->> 'id', '00000000-0000-0000-0000-00000000e001', 'T-GR-010: same id returns the original check-in');
select is(current_setting('t.second')::jsonb ->> 'xp_awarded', current_setting('t.first')::jsonb ->> 'xp_awarded', 'T-GR-010: same XP in the replay');
select is(current_setting('t.second')::jsonb ->> 'replayed', 'true', 'replay is flagged');
select tests.reset_role();
select is((select count(*)::int from public.goal_checkins where id = '00000000-0000-0000-0000-00000000e001'), 1, 'T-GR-010: one row');
select is((select xp from public.creatures where couple_id = current_setting('t.c')::uuid),
  (public.game_rules() -> 'xp' ->> 'proof')::int + (public.game_rules() -> 'xp' ->> 'honor')::int,
  'T-GR-010: no double XP for the creature');
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.submit_checkin('00000000-0000-0000-0000-00000000e002', current_setting('t.gs')::uuid, 'honor', null, null)$$,
  'P0001', 'ERR_ALREADY_CHECKED_IN', 'different id, same goal and day -> ERR_ALREADY_CHECKED_IN');
select tests.act_as(tests.uid('b'));
select throws_ok($$select public.submit_checkin('00000000-0000-0000-0000-00000000e001', current_setting('t.gs')::uuid, 'honor', null, null)$$,
  'P0001', 'ERR_VALIDATION', 'a check-in id owned by someone else is rejected');

-- missed day is closed for good
select tests.reset_role();
select tests.travel_to('2026-11-21 02:00:00+00');
insert into public.couple_days (couple_id, day, status, closes_at, rescue_ends_at)
select current_setting('t.c')::uuid, '2026-11-20', 'missed', w.closes_at, w.rescue_ends_at from public.day_window(current_setting('t.c')::uuid, '2026-11-20') w
on conflict (couple_id, day) do update set status = 'missed';
select tests.act_as(tests.uid('b'));
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gs')::uuid, 'honor', null, null, true)$$,
  'P0001', 'ERR_VALIDATION', 'check-in into a missed day -> ERR_VALIDATION');

-- archived couple
select tests.reset_role();
update public.couples set status = 'archived' where id = current_setting('t.c')::uuid;
select tests.act_as(tests.uid('b'));
select throws_ok($$select public.submit_checkin(gen_random_uuid(), current_setting('t.gs')::uuid, 'honor', null, null)$$,
  'P0001', 'ERR_NOT_IN_COUPLE', 'archived couple -> ERR_NOT_IN_COUPLE');

select * from finish();
rollback;
