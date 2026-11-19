-- Items 11 (defaults use app_now) and 12 (config-driven tokens and invite TTL)
begin;
create extension if not exists pgtap with schema extensions;
select plan(9);

select is((select count(*)::int from information_schema.columns
           where table_schema = 'public' and column_default ~* '(^|[^_a-z])now\(\)'),
          0, 'no column default uses now() any more');

insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000a1', 'a@t.test');
select set_config('app.now_override', '2026-12-15 10:00:00+00', true);

insert into public.couples (id, status, created_by) values
  ('00000000-0000-0000-0000-0000000000c1', 'pending', '00000000-0000-0000-0000-0000000000a1');
select is((select created_at from public.couples where id = '00000000-0000-0000-0000-0000000000c1'),
          '2026-12-15 10:00:00+00'::timestamptz, 'created_at follows app_now()');

select throws_ok($$insert into public.couple_members (couple_id, user_id, role)
                   values ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000a1', 'owner')$$,
                 '23502', null, 'cover_tokens has no default (NOT NULL violation)');
select throws_ok($$insert into public.couple_members (couple_id, user_id, role, cover_tokens)
                   values ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000a1', 'owner', -1)$$,
                 '23514', null, 'negative cover_tokens rejected');

update public.app_config set value = jsonb_set(value, '{cover_tokens_per_month}', '3') where key = 'game_rules';
select is((public.game_rules() ->> 'cover_tokens_per_month')::int, 3, 'game_rules() reflects config change');
select lives_ok($$insert into public.couple_members (couple_id, user_id, role, cover_tokens)
                   values ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000a1', 'owner',
                           (public.game_rules() ->> 'cover_tokens_per_month')::int)$$, 'member gets 3 tokens from config');
select is((select cover_tokens_reset_on from public.couple_members), '2026-12-01'::date, 'reset month is the UTC month of app_now()');

insert into public.invites (couple_id, code, created_by) values
  ('00000000-0000-0000-0000-0000000000c1', 'ABCDEFGH', '00000000-0000-0000-0000-0000000000a1');
select is((select expires_at from public.invites), '2026-12-22 10:00:00+00'::timestamptz, 'invite expires after ttl_days 7');

update public.app_config set value = jsonb_set(value, '{invite,ttl_days}', '2') where key = 'game_rules';
insert into public.invites (couple_id, code, created_by) values
  ('00000000-0000-0000-0000-0000000000c1', 'JKMNPQRS', '00000000-0000-0000-0000-0000000000a1');
select is((select expires_at from public.invites where code = 'JKMNPQRS'), '2026-12-17 10:00:00+00'::timestamptz,
          'invite TTL follows config (2 days)');

select * from finish();
rollback;
