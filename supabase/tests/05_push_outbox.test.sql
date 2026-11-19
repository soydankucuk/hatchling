-- Items 4 (claim_push_batch) and 5 (push_outbox.couple_id)
begin;
create extension if not exists pgtap with schema extensions;
select plan(10);

insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000a1', 'a@t.test');
insert into public.couples (id, status, created_by) values
  ('00000000-0000-0000-0000-0000000000c1', 'active', '00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-0000000000c2', 'active', '00000000-0000-0000-0000-0000000000a1');
insert into public.device_tokens (token, user_id, environment) values
  ('tok1', '00000000-0000-0000-0000-0000000000a1', 'sandbox');

select set_config('app.now_override', '2026-11-20 12:00:00+00', true);

insert into public.push_outbox (id, user_id, couple_id, type, engagement, title, body, send_after, attempts, sent_at) values
  (1, '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000c1', 'nudge', true, 't', 'b', '2026-11-20 11:00:00+00', 0, null),
  (2, '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000c1', 'hatched', false, 't', 'b', '2026-11-20 11:00:00+00', 0, '2026-11-20 11:30:00+00'),
  (3, '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000c2', 'nudge', true, 't', 'b', '2026-11-21 00:00:00+00', 0, null),
  (4, '00000000-0000-0000-0000-0000000000a1', null, 'nudge', true, 't', 'b', '2026-11-20 11:00:00+00', 5, null);

select has_column('public', 'push_outbox', 'couple_id', 'couple_id column exists');
select has_column('public', 'push_outbox', 'claimed_until', 'claimed_until column exists');
select has_index('public', 'push_outbox', 'push_outbox_couple_pending_idx', 'pending-by-couple index exists');

select is((select jsonb_array_length(public.claim_push_batch())), 1,
          'first claim returns only the due, unsent, under-limit row (future / sent / dead rows excluded)');
select is((select (public.claim_push_batch() )::text), '[]', 'second claim does not return the leased row');

select set_config('app.now_override', '2026-11-20 12:03:00+00', true);
with r as (select public.claim_push_batch() as j)
select is((select (j -> 0 ->> 'attempts')::int from r), 2, 'after lease expiry the row returns with attempts = 2');
select is((select attempts from public.push_outbox where id = 1), 2, 'attempts stored');

select set_config('app.now_override', '2026-11-21 00:00:00+00', true);
update public.push_outbox set sent_at = app_now() where id = 1;
select is((select public.claim_push_batch(1) -> 0 ->> 'id'), '3', 'row becomes due when send_after passes');

select set_config('role', 'authenticated', true);
select throws_ok($$select public.claim_push_batch()$$, '42501', null, 'authenticated cannot claim');
select set_config('role', 'postgres', true);

-- couple cascade: deleting the couple removes its outbox rows
delete from public.couples where id = '00000000-0000-0000-0000-0000000000c1';
select is((select count(*)::int from public.push_outbox where couple_id = '00000000-0000-0000-0000-0000000000c1'),
          0, 'outbox rows cascade with the couple');

select * from finish();
rollback;
