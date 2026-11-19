-- Shared pgTAP helpers (schema "tests", local test database only; never in migrations).
-- Named 00_ so it runs first: the helpers are created outside a transaction and
-- stay in the database for the other test files.
--   tests.make_user(tz, label)   new auth user + profile with timezone; remembers uid under label
--   tests.uid(label)             uid of a labelled user
--   tests.act_as(uid)            run following statements as that user (role authenticated + JWT sub)
--   tests.act_as_anon()          run as anon
--   tests.reset_role()           back to the superuser (to inspect tables past RLS)
--   tests.travel_to(ts)          set app_now() (app.now_override) for this transaction
--   tests.travel_back()          app_now() = now() again
create extension if not exists pgtap with schema extensions;
create schema if not exists tests;
grant usage on schema tests to anon, authenticated;

create or replace function tests.make_user(p_tz text default 'UTC', p_label text default null)
returns uuid
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_id uuid := gen_random_uuid();
begin
  insert into auth.users (id, email) values (v_id, 'u' || replace(v_id::text, '-', '') || '@t.test');
  update public.profiles set timezone = p_tz where id = v_id;
  if p_label is not null then
    perform set_config('tests.uid.' || p_label, v_id::text, true);
  end if;
  return v_id;
end;
$$;

create or replace function tests.uid(p_label text)
returns uuid
language sql stable
as $$ select current_setting('tests.uid.' || p_label)::uuid; $$;

create or replace function tests.act_as(p_uid uuid)
returns void
language plpgsql
as $$
begin
  perform set_config('request.jwt.claims',
    json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
end;
$$;

create or replace function tests.act_as_anon()
returns void
language plpgsql
as $$
begin
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  execute 'set local role anon';
end;
$$;

create or replace function tests.reset_role()
returns void
language plpgsql
as $$
begin
  execute 'reset role';
end;
$$;

create or replace function tests.travel_to(p_ts timestamptz)
returns void
language sql
as $$ select set_config('app.now_override', p_ts::text, true); $$;

create or replace function tests.travel_back()
returns void
language sql
as $$ select set_config('app.now_override', '', true); $$;

-- Game fixtures (2c): a couple with members, creature and optional goals, written directly
-- (superuser) so game tests do not depend on create_couple/accept_invite.
--   tests.make_couple(label_a, label_b, tz_a, tz_b)  active couple (label_b null -> pending, one member)
--   tests.make_goal(couple, kind, owner, verification, days)  goal id
create or replace function tests.make_couple(
  p_label_a text, p_label_b text default null, p_tz_a text default 'UTC', p_tz_b text default 'UTC')
returns uuid
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_a uuid := tests.make_user(p_tz_a, p_label_a);
  v_b uuid;
  v_c uuid := gen_random_uuid();
begin
  insert into public.couples (id, status, created_by, activated_at)
  values (v_c, case when p_label_b is null then 'pending' else 'active' end::public.couple_status, v_a,
          case when p_label_b is null then null else public.app_now() end);
  insert into public.couple_members (couple_id, user_id, role, cover_tokens) values (v_c, v_a, 'owner', 2);
  insert into public.creatures (couple_id) values (v_c);
  if p_label_b is not null then
    v_b := tests.make_user(p_tz_b, p_label_b);
    insert into public.couple_members (couple_id, user_id, role, cover_tokens) values (v_c, v_b, 'partner', 2);
  end if;
  return v_c;
end;
$$;

create or replace function tests.make_goal(
  p_couple uuid, p_kind public.goal_kind default 'shared', p_owner uuid default null,
  p_verification public.verification_kind default 'honor',
  p_days smallint[] default '{1,2,3,4,5,6,7}')
returns uuid
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_id uuid := gen_random_uuid();
begin
  insert into public.goals (id, couple_id, kind, owner_id, title, verification, days_of_week)
  values (v_id, p_couple, p_kind, case when p_kind = 'personal' then p_owner end, 'g', p_verification, p_days);
  return v_id;
end;
$$;

grant execute on all functions in schema tests to anon, authenticated;

begin;
select plan(7);

select isnt(tests.make_user('Europe/Istanbul', 'h1'), null, 'make_user returns an id');
select is((select timezone from public.profiles where id = tests.uid('h1')), 'Europe/Istanbul', 'make_user sets timezone');

select tests.travel_to('2026-11-20 12:00:00+00');
select is(public.app_now(), '2026-11-20 12:00:00+00'::timestamptz, 'travel_to sets app_now()');
select tests.travel_back();
select ok(abs(extract(epoch from (public.app_now() - now()))) < 1, 'travel_back restores now()');

select tests.act_as(tests.uid('h1'));
select is(auth.uid(), tests.uid('h1'), 'act_as sets auth.uid()');
select is(current_user::text, 'authenticated', 'act_as switches role');
select tests.reset_role();
select is(current_user::text, 'postgres', 'reset_role returns to the superuser');

select * from finish();
rollback;
