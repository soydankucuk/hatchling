-- Item 1: deleting a user must not fail on created_by-style references
begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'a@t.test'),
  ('00000000-0000-0000-0000-0000000000b1', 'b@t.test'),
  ('00000000-0000-0000-0000-0000000000a2', 'c@t.test');

-- active couple owned by A with partner B
insert into public.couples (id, status, created_by) values
  ('00000000-0000-0000-0000-0000000000c1', 'active', '00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-0000000000c2', 'pending', '00000000-0000-0000-0000-0000000000a2');
insert into public.couple_members (couple_id, user_id, role, cover_tokens) values
  ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000a1', 'owner', 2),
  ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000b1', 'partner', 2),
  ('00000000-0000-0000-0000-0000000000c2', '00000000-0000-0000-0000-0000000000a2', 'owner', 2);
insert into public.invites (couple_id, code, created_by, accepted_by, accepted_at) values
  ('00000000-0000-0000-0000-0000000000c1', 'ABCDEFGH', '00000000-0000-0000-0000-0000000000a1',
   '00000000-0000-0000-0000-0000000000b1', now());
insert into public.invites (couple_id, code, created_by) values
  ('00000000-0000-0000-0000-0000000000c1', 'JKMNPQRS', '00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-0000000000c2', 'TUVWXYZ2', '00000000-0000-0000-0000-0000000000a2');
insert into public.couple_pauses (couple_id, starts_on, ends_on, created_by) values
  ('00000000-0000-0000-0000-0000000000c1', '2026-11-01', '2026-11-03', '00000000-0000-0000-0000-0000000000a1');
insert into public.couple_days (couple_id, day, status, done_user_ids, covered_by, closes_at, rescue_ends_at) values
  ('00000000-0000-0000-0000-0000000000c1', '2026-11-05', 'covered', '{}', '00000000-0000-0000-0000-0000000000a1', now(), now());
insert into public.push_outbox (user_id, type, engagement, title, body) values
  ('00000000-0000-0000-0000-0000000000a1', 'nudge', true, 't', 'b');

select is((select count(*)::int from pg_constraint
           where conname in ('couples_created_by_fkey', 'invites_created_by_fkey', 'invites_accepted_by_fkey',
                             'couple_pauses_created_by_fkey', 'couple_days_covered_by_fkey')
             and confdeltype = 'n'),
          5, 'five FKs are ON DELETE SET NULL');
select col_is_null('public', 'couples', 'created_by', 'couples.created_by nullable');
select col_is_null('public', 'invites', 'created_by', 'invites.created_by nullable');
select col_is_null('public', 'couple_pauses', 'created_by', 'couple_pauses.created_by nullable');

select lives_ok($$select public.prepare_account_deletion('00000000-0000-0000-0000-0000000000a1')$$, 'prepare ok');
select lives_ok($$select public.prepare_account_deletion('00000000-0000-0000-0000-0000000000a1')$$, 'prepare is idempotent');
select lives_ok($$delete from auth.users where id = '00000000-0000-0000-0000-0000000000a1'$$, 'owner can be deleted');

select is((select status::text from public.couples where id = '00000000-0000-0000-0000-0000000000c1'),
          'solo', 'active couple becomes solo and survives');
select is((select count(*)::int from public.couples c, public.invites i, public.couple_pauses p, public.couple_days d
           where c.id = '00000000-0000-0000-0000-0000000000c1' and c.created_by is null
             and i.code = 'ABCDEFGH' and i.created_by is null
             and p.couple_id = c.id and p.created_by is null
             and d.couple_id = c.id and d.covered_by is null),
          1, 'created_by / covered_by references are null');
select ok((select expires_at <= now() from public.invites where code = 'JKMNPQRS'), 'unused invite expired');
select is((select count(*)::int from public.push_outbox), 0, 'unsent push rows removed');

-- pending couple of a lone owner is archived, and the owner can be deleted
select lives_ok($$select public.prepare_account_deletion('00000000-0000-0000-0000-0000000000a2')$$, 'prepare pending ok');
select is((select status::text from public.couples where id = '00000000-0000-0000-0000-0000000000c2'),
          'archived', 'pending couple archived');

select * from finish();
rollback;
