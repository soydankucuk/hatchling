-- accept_invite enqueues partner_joined to the owner (docs/06 §2.2, GR-080)
begin;
select plan(5);

select tests.travel_to('2026-11-20 10:00:00+00');
select tests.make_user('UTC', 'o');
select tests.make_user('UTC', 'p');
update public.profiles set display_name = 'Sam' where id = tests.uid('p');

select tests.act_as(tests.uid('o'));
select set_config('t.code', public.create_couple() -> 'invite' ->> 'code', true);
select tests.act_as(tests.uid('p'));
select public.accept_invite(current_setting('t.code'));
select tests.reset_role();

select is((select count(*)::int from public.push_outbox where type = 'partner_joined'), 1, 'one partner_joined push');
select is((select user_id from public.push_outbox where type = 'partner_joined'), tests.uid('o'), 'it goes to the owner');
select is((select title from public.push_outbox where type = 'partner_joined'), 'Sam joined', 'title names the partner');
select is((select engagement from public.push_outbox where type = 'partner_joined'), false, 'milestone class');
select is((select couple_id from public.push_outbox where type = 'partner_joined'),
  (select couple_id from public.couple_members where user_id = tests.uid('o')), 'push is tied to the couple (archive_couple can cancel it)');

select * from finish();
rollback;
