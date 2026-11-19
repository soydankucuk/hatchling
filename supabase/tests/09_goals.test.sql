-- create_goal / update_goal / archive_goal / reorder_goals; limits T-GR-018; permissions
begin;
select plan(30);

select tests.travel_to('2026-11-20 10:00:00+00');
select tests.make_user('UTC', 'a');
select tests.make_user('UTC', 'b');
select tests.make_user('UTC', 'z');   -- outsider with no couple
select tests.make_user('UTC', 'o');   -- outsider with another couple

-- couple A+B (via the real RPCs)
select tests.act_as(tests.uid('a'));
select set_config('t.code', public.create_couple() -> 'invite' ->> 'code', true);
select tests.act_as(tests.uid('b'));
select public.accept_invite(current_setting('t.code'));
select tests.act_as(tests.uid('o'));
select public.create_couple();

-- no couple
select tests.act_as(tests.uid('z'));
select throws_ok($$select public.create_goal('shared', 'x')$$, 'P0001', 'ERR_NOT_IN_COUPLE', 'create_goal needs a couple');

-- validation
select tests.act_as(tests.uid('a'));
select throws_ok($$select public.create_goal('shared', '   ')$$, 'P0001', 'ERR_VALIDATION', 'empty title');
select throws_ok($$select public.create_goal('shared', repeat('x', 61))$$, 'P0001', 'ERR_VALIDATION', 'title too long');
select throws_ok($$select public.create_goal('shared', 'x', '⭐', 'honor', '{0}')$$, 'P0001', 'ERR_VALIDATION', 'bad weekday 0');
select throws_ok($$select public.create_goal('shared', 'x', '⭐', 'honor', '{8}')$$, 'P0001', 'ERR_VALIDATION', 'bad weekday 8');
select throws_ok($$select public.create_goal('shared', 'x', '⭐', 'honor', '{}')$$, 'P0001', 'ERR_VALIDATION', 'no weekdays');

-- Free limits (T-GR-018): 1 shared per couple + 1 personal per member
select set_config('t.shared', public.create_goal('shared', '  10 min call  ', '📞', 'honor', '{3,1,1}', 'tpl_call') -> 'goal' ->> 'id', true);
select is((select title from public.goals where id = current_setting('t.shared')::uuid), '10 min call', 'title trimmed');
select is((select days_of_week from public.goals where id = current_setting('t.shared')::uuid), '{1,3}'::smallint[], 'weekdays de-duplicated and sorted');
select is((select owner_id from public.goals where id = current_setting('t.shared')::uuid), null, 'shared goal has no owner');
select throws_ok($$select public.create_goal('shared', 'second shared')$$, 'P0001', 'ERR_GOAL_LIMIT', 'Free: second shared goal refused');
select set_config('t.a_pers', public.create_goal('personal', 'Run') -> 'goal' ->> 'id', true);
select is((select owner_id from public.goals where id = current_setting('t.a_pers')::uuid), tests.uid('a'), 'personal goal owned by caller');
select throws_ok($$select public.create_goal('personal', 'Read')$$, 'P0001', 'ERR_GOAL_LIMIT', 'Free: second personal goal refused');
select tests.act_as(tests.uid('b'));
select lives_ok($$select public.create_goal('personal', 'Meditate')$$, 'Free: partner has own personal slot');
select throws_ok($$select public.create_goal('shared', 'another')$$, 'P0001', 'ERR_GOAL_LIMIT', 'Free: shared limit is per couple');

-- positions
select tests.reset_role();
select is((select array_agg(position order by position) from public.goals g
           where g.couple_id = (select couple_id from public.couple_members where user_id = tests.uid('a'))),
          array[0, 1, 2], 'positions are 0,1,2');

-- Plus: 3 + 3 per member; any Plus member lifts the couple
insert into public.user_entitlements (user_id, plus, expires_at) values (tests.uid('b'), true, '2026-12-31 00:00:00+00');
select tests.act_as(tests.uid('a'));
select lives_ok($$select public.create_goal('shared', 's2'), public.create_goal('shared', 's3'),
                        public.create_goal('personal', 'p2'), public.create_goal('personal', 'p3')$$, 'Plus: up to 3 shared and 3 personal');
select throws_ok($$select public.create_goal('shared', 's4')$$, 'P0001', 'ERR_GOAL_LIMIT', 'Plus: 4th shared refused');
select throws_ok($$select public.create_goal('personal', 'p4')$$, 'P0001', 'ERR_GOAL_LIMIT', 'Plus: 4th personal refused');

-- Plus expires: nothing is deleted, but no new goals until under the limit
select tests.travel_to('2027-01-05 10:00:00+00');
select is((select count(*)::int from public.goals where kind = 'shared' and archived_at is null), 3, 'downgrade keeps extra goals');
select throws_ok($$select public.create_goal('shared', 'again')$$, 'P0001', 'ERR_GOAL_LIMIT', 'after Plus expiry: limit is back to Free');
select tests.travel_to('2026-11-20 10:00:00+00');

-- permissions: partner's personal goal
select tests.act_as(tests.uid('b'));
select throws_ok(format($$select public.update_goal(%L, 'hack')$$, current_setting('t.a_pers')), 'P0001', 'ERR_FORBIDDEN', 'cannot edit partner personal goal');
select throws_ok(format($$select public.archive_goal(%L)$$, current_setting('t.a_pers')), 'P0001', 'ERR_FORBIDDEN', 'cannot archive partner personal goal');
select lives_ok(format($$select public.update_goal(%L, 'Call tonight')$$, current_setting('t.shared')), 'either member can edit a shared goal');
select tests.act_as(tests.uid('o'));
select throws_ok(format($$select public.update_goal(%L, 'hack')$$, current_setting('t.shared')), 'P0001', 'ERR_GOAL_NOT_FOUND', 'outsider cannot see the goal');

-- update: verification only without check-ins
select tests.act_as(tests.uid('a'));
select is(public.update_goal(current_setting('t.shared')::uuid, null, null, null, 'proof') -> 'goal' ->> 'verification', 'proof', 'verification editable with zero check-ins');
select tests.reset_role();
insert into public.goal_checkins (id, goal_id, couple_id, user_id, local_day, verification, proof_path)
select gen_random_uuid(), g.id, g.couple_id, tests.uid('a'), '2026-11-20', 'proof', 'x' from public.goals g where g.id = current_setting('t.shared')::uuid;
select tests.act_as(tests.uid('a'));
select throws_ok(format($$select public.update_goal(%L, null, null, null, 'honor')$$, current_setting('t.shared')), 'P0001', 'ERR_VALIDATION', 'verification locked after a check-in');

-- archive keeps history; reorder
select public.archive_goal(current_setting('t.shared')::uuid);
select tests.reset_role();
select ok((select archived_at is not null from public.goals where id = current_setting('t.shared')::uuid), 'archive sets archived_at');
select is((select count(*)::int from public.goal_checkins where goal_id = current_setting('t.shared')::uuid), 1, 'archive keeps check-in history');

-- reorder: caller's order wins, ids from other couples are ignored
select set_config('t.ids', (select array_to_string(array_agg(id order by position desc), ',') from public.goals
                            where archived_at is null and couple_id = public.member_couple_id(tests.uid('a'))
                              and (kind = 'shared' or owner_id = tests.uid('a'))), true);
select tests.act_as(tests.uid('o'));
select public.create_goal('shared', 'other couple goal');
select tests.reset_role();
select set_config('t.other_goal', (select id::text from public.goals g where g.couple_id <> public.member_couple_id(tests.uid('a')) limit 1), true);
select tests.act_as(tests.uid('a'));
select public.reorder_goals(string_to_array(current_setting('t.ids') || ',' || current_setting('t.other_goal'), ',')::uuid[]);
select tests.reset_role();
select is((select array_to_string(array_agg(id order by position), ',') from public.goals
           where archived_at is null and couple_id = public.member_couple_id(tests.uid('a'))
             and (kind = 'shared' or owner_id = tests.uid('a'))),
          (select string_agg(x, ',') from unnest(string_to_array(current_setting('t.ids'), ',')) x),
          'reorder_goals follows the given order');
select is((select position from public.goals where id = current_setting('t.other_goal')::uuid), 0,
          'reorder_goals ignores goals of another couple');

select * from finish();
rollback;
