-- =====================================================================
-- Hatchling: M1 spec fixes (design: docs/m1-fix-design.md)
-- Append-only companion to INIT (0000) and RLS (0100). Runs before 0200 so
-- app_now() and helpers exist for the game functions.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Step 1: app_now, game_rules, local_day, day_window  (items 11, 13)
-- ---------------------------------------------------------------------

-- Single time source (CLAUDE.md rule 2). Tests set app.now_override.
create or replace function public.app_now()
returns timestamptz
language sql stable
set search_path = public, pg_temp
as $$
  select coalesce(nullif(current_setting('app.now_override', true), '')::timestamptz, now());
$$;
revoke all on function public.app_now() from public, anon;
grant execute on function public.app_now() to authenticated, service_role;

-- Config reader used by every game function (no hard-coded numbers).
create or replace function public.game_rules()
returns jsonb
language sql stable security definer
set search_path = public, pg_temp
as $$
  select value from public.app_config where key = 'game_rules';
$$;
revoke all on function public.game_rules() from public, anon, authenticated;
grant execute on function public.game_rules() to service_role;

-- The user's current local calendar date (GR-001).
create or replace function public.local_day(p_uid uuid)
returns date
language sql stable security definer
set search_path = public, pg_temp
as $$
  select (public.app_now() at time zone p.timezone)::date
  from public.profiles p where p.id = p_uid;
$$;
revoke all on function public.local_day(uuid) from public, anon, authenticated;
grant execute on function public.local_day(uuid) to service_role;

-- K1/K2: closes_at = latest member's local (D+1 00:00 + grace_hours) instant;
-- rescue_ends_at = closes_at + rescue_hours (real hours). Members = current
-- (left_at is null) members. No row when the couple has no members.
create or replace function public.day_window(p_couple_id uuid, p_day date)
returns table (closes_at timestamptz, rescue_ends_at timestamptz)
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_rules jsonb := public.game_rules();
  v_close timestamptz;
begin
  select max(((p_day + 1)::timestamp + make_interval(hours => (v_rules ->> 'grace_hours')::int))
             at time zone p.timezone)
    into v_close
  from public.couple_members m
  join public.profiles p on p.id = m.user_id
  where m.couple_id = p_couple_id and m.left_at is null;

  if v_close is null then
    return;
  end if;
  return query select v_close, v_close + make_interval(hours => (v_rules ->> 'rescue_hours')::int);
end;
$$;
revoke all on function public.day_window(uuid, date) from public, anon, authenticated;
grant execute on function public.day_window(uuid, date) to service_role;

-- ---------------------------------------------------------------------
-- Step 2: search_path and function privileges  (item 10, E1)
-- Rule: every RPC = revoke all from public, anon, authenticated + grant
-- execute to authenticated. Every internal function = same revoke, grant to
-- service_role only when needed.
-- ---------------------------------------------------------------------
alter function public.is_couple_member(uuid)         set search_path = public, pg_temp;
alter function public.can_view_since(uuid, timestamptz) set search_path = public, pg_temp;
alter function public.shares_couple_with(uuid)       set search_path = public, pg_temp;
alter function public.handle_new_user()              set search_path = public, pg_temp;

-- New functions get no execute rights for PUBLIC / anon / authenticated.
alter default privileges revoke execute on functions from public;
alter default privileges in schema public revoke execute on functions from anon, authenticated;

revoke all on function public.is_couple_member(uuid)            from public, anon;
revoke all on function public.can_view_since(uuid, timestamptz) from public, anon;
revoke all on function public.shares_couple_with(uuid)          from public, anon;
revoke all on function public.handle_new_user()                 from public, anon, authenticated;
grant execute on function public.is_couple_member(uuid)            to authenticated;
grant execute on function public.can_view_since(uuid, timestamptz) to authenticated;
grant execute on function public.shares_couple_with(uuid)          to authenticated;

-- ---------------------------------------------------------------------
-- Step 3: account deletion leaves history behind  (item 1)
-- "created_by"-style references become nullable, ON DELETE SET NULL.
-- ---------------------------------------------------------------------
alter table public.couples      alter column created_by drop not null;
alter table public.invites      alter column created_by drop not null;
alter table public.couple_pauses alter column created_by drop not null;

alter table public.couples drop constraint if exists couples_created_by_fkey;
alter table public.couples add constraint couples_created_by_fkey
  foreign key (created_by) references public.profiles (id) on delete set null;

alter table public.invites drop constraint if exists invites_created_by_fkey;
alter table public.invites add constraint invites_created_by_fkey
  foreign key (created_by) references public.profiles (id) on delete set null;
alter table public.invites drop constraint if exists invites_accepted_by_fkey;
alter table public.invites add constraint invites_accepted_by_fkey
  foreign key (accepted_by) references public.profiles (id) on delete set null;

alter table public.couple_pauses drop constraint if exists couple_pauses_created_by_fkey;
alter table public.couple_pauses add constraint couple_pauses_created_by_fkey
  foreign key (created_by) references public.profiles (id) on delete set null;

alter table public.couple_days drop constraint if exists couple_days_covered_by_fkey;
alter table public.couple_days add constraint couple_days_covered_by_fkey
  foreign key (covered_by) references public.profiles (id) on delete set null;

-- Called by the delete-account Edge Function (service role) before deleteUser.
-- Idempotent. A couple that keeps another member goes solo; a couple left
-- without anyone (pending, or solo whose last member leaves) is archived.
create or replace function public.prepare_account_deletion(p_uid uuid)
returns void
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_now timestamptz := public.app_now();
begin
  -- couples where p_uid is an open member and nobody else is: archive
  update public.couples c
     set status = 'archived', archived_at = coalesce(c.archived_at, v_now)
   where c.status <> 'archived'
     and exists (select 1 from public.couple_members m
                 where m.couple_id = c.id and m.user_id = p_uid and m.left_at is null)
     and not exists (select 1 from public.couple_members m
                     where m.couple_id = c.id and m.user_id <> p_uid and m.left_at is null);

  -- active couples with a remaining partner: solo
  update public.couples c
     set status = 'solo'
   where c.status = 'active'
     and exists (select 1 from public.couple_members m
                 where m.couple_id = c.id and m.user_id = p_uid and m.left_at is null);

  -- unused invites made by the user stop working
  update public.invites
     set expires_at = least(expires_at, v_now)
   where created_by = p_uid and accepted_at is null;

  -- unsent pushes to the user are pointless
  delete from public.push_outbox where user_id = p_uid and sent_at is null;
end;
$$;
revoke all on function public.prepare_account_deletion(uuid) from public, anon, authenticated;
grant execute on function public.prepare_account_deletion(uuid) to service_role;

-- ---------------------------------------------------------------------
-- Step 4: time defaults via app_now(), cover tokens and invite TTL from config
-- (items 11, 12)
-- ---------------------------------------------------------------------
-- Every plain "default now()" column in public becomes "default app_now()".
do $$
declare r record;
begin
  for r in
    select c.table_name, c.column_name
    from information_schema.columns c
    join information_schema.tables t
      on t.table_schema = c.table_schema and t.table_name = c.table_name and t.table_type = 'BASE TABLE'
    where c.table_schema = 'public' and c.column_default = 'now()'
  loop
    execute format('alter table public.%I alter column %I set default public.app_now()',
                   r.table_name, r.column_name);
  end loop;
end
$$;

-- GR-033: token month is the UTC month.
alter table public.couple_members
  alter column cover_tokens_reset_on
  set default (date_trunc('month', public.app_now() at time zone 'UTC')::date);

-- Cover tokens come from app_config.game_rules.cover_tokens_per_month; the
-- writer functions must set them explicitly (no default, NOT NULL stays).
alter table public.couple_members drop constraint if exists couple_members_cover_tokens_check;
alter table public.couple_members add constraint couple_members_cover_tokens_check check (cover_tokens >= 0);
alter table public.couple_members alter column cover_tokens drop default;

-- Invite lifetime comes from app_config.game_rules.invite.ttl_days.
alter table public.invites alter column expires_at
  set default (public.app_now() + make_interval(days => (public.game_rules() -> 'invite' ->> 'ttl_days')::int));
