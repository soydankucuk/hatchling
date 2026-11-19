-- accept_invite failures: expired, own, validation, rate limit (docs/05 §1.3)
begin;
select plan(10);

select tests.travel_to('2026-11-20 10:00:00+00');
select tests.make_user('UTC', 'a');
select tests.make_user('UTC', 'b');

select tests.act_as(tests.uid('a'));
select set_config('t.code', public.create_couple() -> 'invite' ->> 'code', true);
select throws_ok($$select public.accept_invite(current_setting('t.code'))$$, 'P0001', 'ERR_INVITE_OWN', 'accept: own invite');
select throws_ok($$select public.accept_invite(null)$$, 'P0001', 'ERR_VALIDATION', 'accept: null code');

-- expired by time (ttl 7 days)
select tests.travel_to('2026-11-27 10:00:00+00');
select tests.act_as(tests.uid('b'));
select is(public.accept_invite(current_setting('t.code')), '{"error":"ERR_INVITE_INVALID"}'::jsonb, 'accept: expired invite');
select tests.reset_role();
select is((select status::text from public.couples limit 1), 'pending', 'expired invite did not activate the couple');
select is((select count(*)::int from public.couple_members), 1, 'expired invite did not add a member');

-- rate limit: max_failed_attempts_per_hour = 5 (1 failed so far)
select tests.act_as(tests.uid('b'));
select lives_ok($$select public.accept_invite('AAAAAAA' || i) from generate_series(2, 5) i$$, 'four more failed attempts are tolerated');
select throws_ok($$select public.accept_invite('KKKKKKKK')$$, 'P0001', 'ERR_INVITE_RATE_LIMITED', 'sixth attempt is rate limited');
select throws_ok($$select public.peek_invite('KKKKKKKK')$$, 'P0001', 'ERR_INVITE_RATE_LIMITED', 'peek is rate limited too');

-- a valid code is blocked while limited, works after the hour passes
select tests.act_as(tests.uid('a'));
select tests.travel_to('2026-11-27 10:00:00+00');
select tests.reset_role();
update public.invites set expires_at = '2026-12-30 00:00:00+00';
select tests.act_as(tests.uid('b'));
select throws_ok($$select public.accept_invite(current_setting('t.code'))$$, 'P0001', 'ERR_INVITE_RATE_LIMITED', 'valid code blocked during rate limit');
select tests.travel_to('2026-11-27 11:00:01+00');
select is(public.accept_invite(current_setting('t.code')) -> 'couple' ->> 'status', 'active', 'accepted after the hour passed');

select * from finish();
rollback;
