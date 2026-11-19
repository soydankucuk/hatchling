-- Items 2 and 3: proof photo visibility, insert, delete, no update
begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

-- A owns couple C1 since 2026-11-01; B joins 2026-11-10; D is in another couple C2
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'a@t.test'),
  ('00000000-0000-0000-0000-0000000000b1', 'b@t.test'),
  ('00000000-0000-0000-0000-0000000000d1', 'd@t.test');
insert into public.couples (id, status, created_by) values
  ('00000000-0000-0000-0000-0000000000c1', 'active', '00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-0000000000c2', 'active', '00000000-0000-0000-0000-0000000000d1'),
  ('00000000-0000-0000-0000-0000000000c3', 'archived', '00000000-0000-0000-0000-0000000000a1');
insert into public.couple_members (couple_id, user_id, role, cover_tokens, joined_at) values
  ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000a1', 'owner', 2, '2026-11-01 00:00:00+00'),
  ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000b1', 'partner', 2, '2026-11-10 00:00:00+00'),
  ('00000000-0000-0000-0000-0000000000c2', '00000000-0000-0000-0000-0000000000d1', 'owner', 2, '2026-11-01 00:00:00+00');
insert into public.couple_members (couple_id, user_id, role, cover_tokens, joined_at, left_at) values
  ('00000000-0000-0000-0000-0000000000c3', '00000000-0000-0000-0000-0000000000a1', 'owner', 2, '2026-10-01 00:00:00+00', '2026-10-20 00:00:00+00');
insert into public.goals (id, couple_id, kind, owner_id, title) values
  ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000c1', 'personal',
   '00000000-0000-0000-0000-0000000000a1', 'g');

-- A's photos: one before B joined (p_old), one after (p_new), one never attached (p_free)
insert into public.goal_checkins (id, goal_id, couple_id, user_id, local_day, verification, proof_path, created_at) values
  ('00000000-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000c1',
   '00000000-0000-0000-0000-0000000000a1', '2026-11-05', 'proof',
   '00000000-0000-0000-0000-0000000000c1/00000000-0000-0000-0000-0000000000a1/00000000-0000-0000-0000-0000000000f1.jpg',
   '2026-11-05 10:00:00+00'),
  ('00000000-0000-0000-0000-0000000000f2', '00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000c1',
   '00000000-0000-0000-0000-0000000000a1', '2026-11-12', 'proof',
   '00000000-0000-0000-0000-0000000000c1/00000000-0000-0000-0000-0000000000a1/00000000-0000-0000-0000-0000000000f2.jpg',
   '2026-11-12 10:00:00+00');
insert into storage.objects (bucket_id, name, owner) values
  ('proofs', '00000000-0000-0000-0000-0000000000c1/00000000-0000-0000-0000-0000000000a1/00000000-0000-0000-0000-0000000000f1.jpg', '00000000-0000-0000-0000-0000000000a1'),
  ('proofs', '00000000-0000-0000-0000-0000000000c1/00000000-0000-0000-0000-0000000000a1/00000000-0000-0000-0000-0000000000f2.jpg', '00000000-0000-0000-0000-0000000000a1'),
  ('proofs', '00000000-0000-0000-0000-0000000000c1/00000000-0000-0000-0000-0000000000a1/00000000-0000-0000-0000-0000000000f3.jpg', '00000000-0000-0000-0000-0000000000a1'),
  ('proofs', 'garbage', '00000000-0000-0000-0000-0000000000a1');

-- as B (partner who joined later)
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000b1","role":"authenticated"}', true);
set local role authenticated;
select is((select count(*)::int from storage.objects where bucket_id = 'proofs' and name like '%f1.jpg'),
          0, 'B cannot see a photo from before joining');
select is((select count(*)::int from storage.objects where bucket_id = 'proofs' and name like '%f2.jpg'),
          1, 'B sees a photo from after joining');
select is((select count(*)::int from storage.objects where bucket_id = 'proofs' and name like '%f3.jpg'),
          0, 'B cannot see an upload not attached to a check-in');
select lives_ok($$select count(*) from storage.objects where bucket_id = 'proofs'$$, 'malformed paths do not raise');

-- as D (other couple)
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000d1","role":"authenticated"}', true);
select is((select count(*)::int from storage.objects where bucket_id = 'proofs'), 0, 'other couple sees nothing');

-- as A (owner); Storage blocks plain SQL deletes unless this flag is set
select set_config('storage.allow_delete_query', 'true', true);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000a1","role":"authenticated"}', true);
select is((select count(*)::int from storage.objects where bucket_id = 'proofs' and name like '0000%'), 3,
          'A sees all own photos');

with u as (update storage.objects set name = name || 'x' where bucket_id = 'proofs' returning 1)
select is((select count(*)::int from u), 0, 'UPDATE is not allowed on any object');

with d as (delete from storage.objects where bucket_id = 'proofs'
           and name like '%f1.jpg' returning 1)
select is((select count(*)::int from d), 0, 'attached photo cannot be deleted');
with d as (delete from storage.objects where bucket_id = 'proofs'
           and name like '%f3.jpg' returning 1)
select is((select count(*)::int from d), 1, 'unattached own photo can be deleted');

-- inserts
select lives_ok($$insert into storage.objects (bucket_id, name, owner) values
  ('proofs', '00000000-0000-0000-0000-0000000000c1/00000000-0000-0000-0000-0000000000a1/00000000-0000-0000-0000-0000000000f9.jpg',
   '00000000-0000-0000-0000-0000000000a1')$$, 'A can upload to own folder in own couple');
select throws_ok($$insert into storage.objects (bucket_id, name, owner) values
  ('proofs', '00000000-0000-0000-0000-0000000000c1/00000000-0000-0000-0000-0000000000b1/00000000-0000-0000-0000-0000000000f8.jpg',
   '00000000-0000-0000-0000-0000000000a1')$$, '42501', null, 'A cannot upload into B''s folder');
select throws_ok($$insert into storage.objects (bucket_id, name, owner) values
  ('proofs', '00000000-0000-0000-0000-0000000000c1/00000000-0000-0000-0000-0000000000a1/00000000-0000-0000-0000-0000000000f7.png',
   '00000000-0000-0000-0000-0000000000a1')$$, '42501', null, '.png path rejected');
select throws_ok($$insert into storage.objects (bucket_id, name, owner) values
  ('proofs', '00000000-0000-0000-0000-0000000000c3/00000000-0000-0000-0000-0000000000a1/00000000-0000-0000-0000-0000000000f6.jpg',
   '00000000-0000-0000-0000-0000000000a1')$$, '42501', null, 'upload into an archived couple (left member) rejected');

select * from finish();
rollback;
