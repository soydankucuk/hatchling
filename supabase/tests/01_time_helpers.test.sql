-- Items 11 (app_now) and 13 (local_day, day_window)
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

-- app_now
select set_config('app.now_override', '', true);
select ok(abs(extract(epoch from (public.app_now() - now()))) < 1, 'app_now() = now() without override');
select set_config('app.now_override', '2026-11-20 12:00:00+00', true);
select is(public.app_now(), '2026-11-20 12:00:00+00'::timestamptz, 'override is honoured');
select set_config('app.now_override', '', true);
select ok(abs(extract(epoch from (public.app_now() - now()))) < 1, 'empty override falls back to now()');
select has_function('public', 'game_rules', 'game_rules() exists');

-- fixtures
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'a@t.test'),
  ('00000000-0000-0000-0000-0000000000b1', 'b@t.test');
update public.profiles set timezone = 'Europe/Istanbul'  where id = '00000000-0000-0000-0000-0000000000a1';
update public.profiles set timezone = 'America/New_York' where id = '00000000-0000-0000-0000-0000000000b1';
insert into public.couples (id, status, created_by) values
  ('00000000-0000-0000-0000-0000000000c1', 'active', '00000000-0000-0000-0000-0000000000a1');
insert into public.couple_members (couple_id, user_id, role, cover_tokens) values
  ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000a1', 'owner', 2),
  ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000b1', 'partner', 2);

-- T-GR-001 golden example
select is((select closes_at from public.day_window('00000000-0000-0000-0000-0000000000c1', '2026-11-20')),
          '2026-11-21 08:00:00+00'::timestamptz, 'T-GR-001 closes_at');
select is((select rescue_ends_at from public.day_window('00000000-0000-0000-0000-0000000000c1', '2026-11-20')),
          '2026-11-22 08:00:00+00'::timestamptz, 'T-GR-001 rescue_ends_at');
-- DST end night (NY 2026-11-01 is 25h)
select is((select closes_at from public.day_window('00000000-0000-0000-0000-0000000000c1', '2026-10-31')),
          '2026-11-01 08:00:00+00'::timestamptz, 'DST end: closes_at 08:00Z');
-- DST start night (NY 2027-03-14 is 23h)
select is((select closes_at from public.day_window('00000000-0000-0000-0000-0000000000c1', '2027-03-13')),
          '2027-03-14 07:00:00+00'::timestamptz, 'DST start: closes_at 07:00Z');

-- a member who left is ignored
update public.couple_members set left_at = now() where user_id = '00000000-0000-0000-0000-0000000000b1';
select is((select closes_at from public.day_window('00000000-0000-0000-0000-0000000000c1', '2026-11-20')),
          '2026-11-21 00:00:00+00'::timestamptz, 'only open members count (Istanbul 03:00 = 00:00Z)');
select is((select count(*)::int from public.day_window('00000000-0000-0000-0000-0000000000ff', '2026-11-20')),
          0, 'unknown couple: no row');

-- local_day
select set_config('app.now_override', '2026-11-21 02:00:00+00', true);
select is(public.local_day('00000000-0000-0000-0000-0000000000a1'), '2026-11-21'::date, 'local_day Istanbul');
select is(public.local_day('00000000-0000-0000-0000-0000000000b1'), '2026-11-20'::date, 'local_day New York');

select * from finish();
rollback;
