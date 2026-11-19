-- update_timezone (GR-005), rename_creature, user_has_plus/couple_has_plus (GR-060), privileges
begin;
select plan(25);

select tests.travel_to('2026-11-20 10:00:00+00');
select tests.make_user('UTC', 'a');
select tests.make_user('UTC', 'b');
select tests.make_user('UTC', 'z');

-- timezone
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.update_timezone('Mars/Olympus')$$, 'P0001', 'ERR_TZ_INVALID', 'unknown zone rejected');
select throws_ok($$select public.update_timezone('')$$, 'P0001', 'ERR_TZ_INVALID', 'empty zone rejected');
select throws_ok($$select public.update_timezone(null)$$, 'P0001', 'ERR_TZ_INVALID', 'null zone rejected');
select is(public.update_timezone('Europe/Istanbul') ->> 'timezone', 'Europe/Istanbul', 'first change allowed');
select tests.reset_role();
select is((select timezone_changed_at from public.profiles where id = tests.uid('a')), '2026-11-20 10:00:00+00'::timestamptz, 'change time recorded via app_now()');
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.update_timezone('America/New_York')$$, 'P0001', 'ERR_TZ_COOLDOWN', 'second change inside cooldown refused');
select is(public.update_timezone('Europe/Istanbul') ->> 'timezone', 'Europe/Istanbul', 'setting the same zone is a no-op even in cooldown');
select tests.travel_to('2026-11-20 15:59:59+00');
select throws_ok($$select public.update_timezone('America/New_York')$$, 'P0001', 'ERR_TZ_COOLDOWN', 'still cooling down just before 6h');
select tests.travel_to('2026-11-20 16:00:00+00');
select is(public.update_timezone('America/New_York') ->> 'timezone', 'America/New_York', 'allowed after the cooldown');

-- existing couple_days are not recomputed (GR-005)
select tests.travel_to('2026-11-20 10:00:00+00');
select tests.reset_role();
select tests.act_as(tests.uid('b'));
select set_config('t.code', public.create_couple() -> 'invite' ->> 'code', true);
select tests.act_as(tests.uid('a'));
select public.accept_invite(current_setting('t.code'));
select tests.reset_role();
select set_config('t.closes', (select closes_at::text from public.couple_days limit 1), true);
select tests.act_as(tests.uid('a'));
select tests.travel_to('2026-11-21 10:00:00+00');
select public.update_timezone('Asia/Tokyo');
select tests.reset_role();
select is((select closes_at::text from public.couple_days limit 1), current_setting('t.closes'), 'timezone change keeps existing closes_at');

-- rename_creature
select tests.act_as(tests.uid('z'));
select throws_ok($$select public.rename_creature('Mochi')$$, 'P0001', 'ERR_NOT_IN_COUPLE', 'rename needs a couple');
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.rename_creature('   ')$$, 'P0001', 'ERR_VALIDATION', 'blank name refused');
select throws_ok($$select public.rename_creature(repeat('m', 21))$$, 'P0001', 'ERR_VALIDATION', '21 chars refused');
select is(public.rename_creature('  Mo' || chr(7) || 'chi  ') -> 'creature' ->> 'name', 'Mochi', 'trims and strips control characters');
select tests.act_as(tests.uid('b'));
select is(public.rename_creature(repeat('m', 20)) -> 'creature' ->> 'name', repeat('m', 20), 'either member may rename; 20 chars ok');

-- Plus helpers
select tests.reset_role();
select ok(not public.user_has_plus(tests.uid('a')), 'no entitlement row: no Plus');
insert into public.user_entitlements (user_id, plus, expires_at) values
  (tests.uid('a'), true, null), (tests.uid('b'), true, '2026-11-25 00:00:00+00'), (tests.uid('z'), false, null);
select tests.travel_to('2026-11-20 10:00:00+00');
select ok(public.user_has_plus(tests.uid('a')), 'plus without expiry');
select ok(public.user_has_plus(tests.uid('b')), 'plus before expiry');
select ok(not public.user_has_plus(tests.uid('z')), 'plus=false');
select tests.travel_to('2026-11-25 00:00:00+00');
select ok(not public.user_has_plus(tests.uid('b')), 'plus expired (app_now time travel)');
select ok(public.couple_has_plus((select couple_id from public.couple_members where user_id = tests.uid('b'))), 'couple has Plus if any member has it');
update public.user_entitlements set plus = false where user_id = tests.uid('a');
select ok(not public.couple_has_plus((select couple_id from public.couple_members where user_id = tests.uid('b'))), 'couple without a Plus member has no Plus');

-- privileges: RPCs for authenticated, internals closed
select ok(has_function_privilege('authenticated', 'public.create_couple()', 'EXECUTE')
      and has_function_privilege('authenticated', 'public.accept_invite(text)', 'EXECUTE')
      and has_function_privilege('authenticated', 'public.update_timezone(text)', 'EXECUTE')
      and has_function_privilege('authenticated', 'public.reorder_goals(uuid[])', 'EXECUTE'), 'RPCs are executable by authenticated');
select ok(not has_function_privilege('authenticated', 'public.user_has_plus(uuid)', 'EXECUTE')
      and not has_function_privilege('authenticated', 'public.couple_has_plus(uuid)', 'EXECUTE')
      and not has_function_privilege('authenticated', 'public.member_couple_id(uuid)', 'EXECUTE')
      and not has_function_privilege('authenticated', 'public.create_invite_row(uuid, uuid)', 'EXECUTE'),
      'internal helpers are not executable by authenticated');
select ok(not has_function_privilege('anon', 'public.create_couple()', 'EXECUTE'), 'anon cannot call RPCs');

select * from finish();
rollback;
