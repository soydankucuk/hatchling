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
