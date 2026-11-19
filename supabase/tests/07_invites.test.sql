-- create_couple, regenerate_invite, peek_invite, accept_invite (docs/05 §1.1-1.3b)
begin;
select plan(34);

select tests.travel_to('2026-11-20 10:00:00+00');
select tests.make_user('Europe/Istanbul', 'a');
select tests.make_user('America/New_York', 'b');
select tests.make_user('UTC', 'c');
select tests.make_user('UTC', 'd');

-- unauthenticated
select tests.act_as_anon();
select throws_ok($$select public.create_couple()$$, '42501', null, 'anon cannot call create_couple');
select tests.reset_role();
select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$select public.create_couple()$$, '28000', 'ERR_UNAUTHENTICATED', 'no uid -> ERR_UNAUTHENTICATED');
select tests.reset_role();

-- create_couple
select tests.act_as(tests.uid('a'));
select set_config('t.created', public.create_couple()::text, true);
select is(current_setting('t.created')::jsonb -> 'couple' ->> 'status', 'pending', 'create_couple: couple is pending');
select is(current_setting('t.created')::jsonb -> 'creature' ->> 'stage', '0', 'create_couple: creature is an egg');
select matches(current_setting('t.created')::jsonb -> 'invite' ->> 'code', '^[A-HJ-KM-NP-Z2-9]{8}$', 'create_couple: invite code format');
select is(current_setting('t.created')::jsonb -> 'invite' ->> 'expires_at', '2026-11-27T10:00:00+00:00', 'create_couple: invite lives ttl_days (7)');
select is(current_setting('t.created')::jsonb -> 'invite' ->> 'url', 'https://example.com/i/' || (current_setting('t.created')::jsonb -> 'invite' ->> 'code'),
          'create_couple: invite url from links.invite_base');
select tests.reset_role();
select set_config('t.code', current_setting('t.created')::jsonb -> 'invite' ->> 'code', true);
select is((select cover_tokens from public.couple_members where user_id = tests.uid('a')),
          (public.game_rules() ->> 'cover_tokens_per_month')::int, 'create_couple: owner gets config cover tokens');
select is((select role from public.couple_members where user_id = tests.uid('a')), 'owner', 'create_couple: caller is owner');

-- one couple per person
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.create_couple()$$, 'P0001', 'ERR_ALREADY_IN_COUPLE', 'second create_couple fails');

-- regenerate_invite
select set_config('t.regen', public.regenerate_invite()::text, true);
select isnt(current_setting('t.regen')::jsonb -> 'invite' ->> 'code', current_setting('t.code'), 'regenerate_invite: new code');
select tests.reset_role();
select ok((select expires_at <= public.app_now() from public.invites where code = current_setting('t.code')),
          'regenerate_invite: old invite expired');
select set_config('t.old', current_setting('t.code'), true);
select set_config('t.code', current_setting('t.regen')::jsonb -> 'invite' ->> 'code', true);

-- regenerate_invite permissions: a non-member
select tests.act_as(tests.uid('c'));
select throws_ok($$select public.regenerate_invite()$$, 'P0001', 'ERR_NOT_IN_COUPLE', 'regenerate_invite without couple');

-- peek: own invite, unknown, expired(old), valid (with sloppy formatting)
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.peek_invite(current_setting('t.code'))$$, 'P0001', 'ERR_INVITE_OWN', 'peek: own invite');
select tests.act_as(tests.uid('b'));
select is(public.peek_invite('ZZZZZZZZ'), '{"error":"ERR_INVITE_INVALID"}'::jsonb, 'peek: unknown code');
select is(public.peek_invite(current_setting('t.old')), '{"error":"ERR_INVITE_INVALID"}'::jsonb, 'peek: replaced (expired) code');
select is(public.peek_invite(' ' || lower(substr(current_setting('t.code'), 1, 4)) || '-' || substr(current_setting('t.code'), 5) || ' ') ->> 'inviter_name',
          'Me', 'peek: normalizes the code and returns inviter name');
select ok(not (public.peek_invite(current_setting('t.code')) ? 'couple_id'), 'peek: never returns the couple id');
select tests.reset_role();
select is((select count(*)::int from public.invite_attempts where user_id = tests.uid('b') and not success),
          2, 'peek: failed lookups are logged');

-- accept: a joined partner in the middle of an open day gets recomputed windows
select tests.act_as(tests.uid('a'));
select tests.reset_role();
insert into public.couple_days (couple_id, day, closes_at, rescue_ends_at)
select m.couple_id, '2026-11-19', w.closes_at, w.rescue_ends_at
from public.couple_members m, public.day_window(m.couple_id, '2026-11-19') w
where m.user_id = tests.uid('a');
select set_config('t.closes_before', (select closes_at::text from public.couple_days limit 1), true);

select tests.act_as(tests.uid('b'));
select set_config('t.accepted', public.accept_invite(lower(current_setting('t.code')))::text, true);
select is(current_setting('t.accepted')::jsonb -> 'couple' ->> 'status', 'active', 'accept_invite: couple is active');
select ok(current_setting('t.accepted')::jsonb -> 'couple' ->> 'activated_at' is not null, 'accept_invite: activated_at set');
select tests.reset_role();
select is((select cover_tokens from public.couple_members where user_id = tests.uid('b')),
          (public.game_rules() ->> 'cover_tokens_per_month')::int, 'accept_invite: partner gets config cover tokens');
select is((select role from public.couple_members where user_id = tests.uid('b')), 'partner', 'accept_invite: caller is partner');
select ok((select accepted_at is not null and accepted_by = tests.uid('b') from public.invites where code = current_setting('t.code')),
          'accept_invite: invite marked used');
select is((select closes_at from public.couple_days where day = '2026-11-19'),
          '2026-11-20 08:00:00+00'::timestamptz, 'accept_invite: open day closes_at recomputed forward (NY member)');
select is((select rescue_ends_at from public.couple_days where day = '2026-11-19'),
          '2026-11-21 08:00:00+00'::timestamptz, 'accept_invite: rescue_ends_at recomputed forward');
select is((select count(*)::int from public.couple_days where day = '2026-11-20'), 1, 'accept_invite: today row created');
select is((select count(*)::int from public.couple_events where type = 'partner_joined'), 1, 'accept_invite: partner_joined event');
select is((select count(*)::int from public.invite_attempts where user_id = tests.uid('b') and success), 1, 'accept_invite: success logged');

-- used invite is invalid for a third person
select tests.act_as(tests.uid('c'));
select is(public.accept_invite(current_setting('t.code')), '{"error":"ERR_INVITE_INVALID"}'::jsonb, 'accept: used invite is invalid');

-- someone who is already in a couple cannot accept another invite
select tests.reset_role();
select tests.act_as(tests.uid('d'));
select set_config('t.d_code', public.create_couple() -> 'invite' ->> 'code', true);
select tests.act_as(tests.uid('c'));
select tests.reset_role();
select tests.act_as(tests.uid('b'));
select throws_ok($$select public.accept_invite(current_setting('t.d_code'))$$, 'P0001', 'ERR_ALREADY_IN_COUPLE',
                 'accept: already in a couple');
select tests.reset_role();
select is((select count(*)::int from public.couple_members where user_id = tests.uid('b') and left_at is null), 1,
          'one open membership per person');

-- regenerate_invite refuses an active couple and a partner
select tests.act_as(tests.uid('b'));
select throws_ok($$select public.regenerate_invite()$$, 'P0001', 'ERR_FORBIDDEN', 'regenerate_invite: partner is not the owner');
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.regenerate_invite()$$, 'P0001', 'ERR_COUPLE_NOT_ACTIVE', 'regenerate_invite: only pending couples');

select * from finish();
rollback;
