-- =====================================================================
-- Hatchling: core functions, part A (docs/05 §1.1-1.3b, 1.5-1.8, 1.13, 1.16, 1.20)
-- Couples, invites, goals, creature name, timezone, Plus helpers.
-- Part B (submit_checkin, streaks, stage logic, pushes, nudges, pauses,
-- home state, memory) comes in a later migration.
-- Rules: security definer, search_path pinned, errors 'ERR_*' with P0001,
-- numbers from game_rules(), time from app_now().
-- =====================================================================

-- ---------------------------------------------------------------------
-- Internal helpers (no grants: only other definer functions call them)
-- ---------------------------------------------------------------------

-- Plus status of one user (GR-060).
create or replace function public.user_has_plus(p_uid uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.user_entitlements e
    where e.user_id = p_uid and e.plus
      and (e.expires_at is null or e.expires_at > public.app_now())
  );
$$;
revoke all on function public.user_has_plus(uuid) from public, anon, authenticated;
grant execute on function public.user_has_plus(uuid) to service_role;

-- A couple has Plus if any present member has it (GR-060).
create or replace function public.couple_has_plus(p_couple_id uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.couple_members m
    where m.couple_id = p_couple_id and m.left_at is null
      and public.user_has_plus(m.user_id)
  );
$$;
revoke all on function public.couple_has_plus(uuid) from public, anon, authenticated;
grant execute on function public.couple_has_plus(uuid) to service_role;

-- The caller's non-archived couple (null if none).
create or replace function public.member_couple_id(p_uid uuid)
returns uuid
language sql stable security definer
set search_path = public, pg_temp
as $$
  select m.couple_id
  from public.couple_members m
  join public.couples c on c.id = m.couple_id
  where m.user_id = p_uid and m.left_at is null and c.status <> 'archived';
$$;
revoke all on function public.member_couple_id(uuid) from public, anon, authenticated;

-- Upper-case, drop spaces and hyphens.
create or replace function public.normalize_invite_code(p_code text)
returns text
language sql immutable
set search_path = public, pg_temp
as $$
  select regexp_replace(upper(btrim(p_code)), '[\s-]', '', 'g');
$$;
revoke all on function public.normalize_invite_code(text) from public, anon, authenticated;

-- Rate limit: too many failed attempts in the last hour (docs/05 §1.3).
create or replace function public.assert_invite_not_rate_limited(p_uid uuid)
returns void
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_max int := (public.game_rules() -> 'invite' ->> 'max_failed_attempts_per_hour')::int;
begin
  if (select count(*) from public.invite_attempts a
      where a.user_id = p_uid and not a.success
        and a.attempted_at > public.app_now() - interval '1 hour') >= v_max then
    raise exception 'ERR_INVITE_RATE_LIMITED' using errcode = 'P0001';
  end if;
end;
$$;
revoke all on function public.assert_invite_not_rate_limited(uuid) from public, anon, authenticated;

-- New invite with a random 8-char code (retry on collision, up to 5 times).
create or replace function public.create_invite_row(p_couple_id uuid, p_uid uuid)
returns public.invites
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  c_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  c_positions constant int[] := array[0, 1, 2, 3, 4, 5, 10, 11]; -- skip uuid version/variant bytes
  v_row public.invites;
  v_code text;
  v_bytes bytea;
  v_try int;
  i int;
begin
  for v_try in 1..5 loop
    v_bytes := uuid_send(gen_random_uuid());
    v_code := '';
    for i in 1..8 loop
      v_code := v_code || substr(c_alphabet, (get_byte(v_bytes, c_positions[i]) % length(c_alphabet)) + 1, 1);
    end loop;
    begin
      insert into public.invites (couple_id, code, created_by)
      values (p_couple_id, v_code, p_uid)
      returning * into v_row;
      return v_row;
    exception when unique_violation then
      null; -- try another code
    end;
  end loop;
  raise exception 'ERR_VALIDATION' using errcode = 'P0001';
end;
$$;
revoke all on function public.create_invite_row(uuid, uuid) from public, anon, authenticated;

create or replace function public.invite_json(p_inv public.invites)
returns jsonb
language sql stable security definer
set search_path = public, pg_temp
as $$
  select jsonb_build_object(
    'code', p_inv.code,
    'expires_at', p_inv.expires_at,
    'url', coalesce((select value ->> 'invite_base' from public.app_config where key = 'links'), '') || p_inv.code
  );
$$;
revoke all on function public.invite_json(public.invites) from public, anon, authenticated;

create or replace function public.couple_json(p_couple_id uuid)
returns jsonb
language sql stable security definer
set search_path = public, pg_temp
as $$
  select jsonb_build_object(
    'id', c.id, 'status', c.status, 'paused_until', c.paused_until,
    'current_streak', c.current_streak, 'best_streak', c.best_streak,
    'created_at', c.created_at, 'activated_at', c.activated_at)
  from public.couples c where c.id = p_couple_id;
$$;
revoke all on function public.couple_json(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 1.1 create_couple
-- ---------------------------------------------------------------------
create or replace function public.create_couple()
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_couple_id uuid;
  v_inv public.invites;
  v_tokens int := (public.game_rules() ->> 'cover_tokens_per_month')::int;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  if exists (select 1 from public.couple_members m where m.user_id = v_uid and m.left_at is null) then
    raise exception 'ERR_ALREADY_IN_COUPLE' using errcode = 'P0001';
  end if;

  insert into public.couples (status, created_by) values ('pending', v_uid)
  returning id into v_couple_id;
  insert into public.couple_members (couple_id, user_id, role, cover_tokens)
  values (v_couple_id, v_uid, 'owner', v_tokens);
  insert into public.creatures (couple_id) values (v_couple_id);
  v_inv := public.create_invite_row(v_couple_id, v_uid);

  return jsonb_build_object(
    'couple', public.couple_json(v_couple_id),
    'invite', public.invite_json(v_inv),
    'creature', (select to_jsonb(c) from public.creatures c where c.couple_id = v_couple_id));
end;
$$;

-- ---------------------------------------------------------------------
-- 1.2 regenerate_invite
-- ---------------------------------------------------------------------
create or replace function public.regenerate_invite()
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_couple_id uuid;
  v_status public.couple_status;
  v_role text;
  v_inv public.invites;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  select c.id, c.status, m.role into v_couple_id, v_status, v_role
  from public.couple_members m join public.couples c on c.id = m.couple_id
  where m.user_id = v_uid and m.left_at is null and c.status <> 'archived'
  for update of c;
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  if v_role <> 'owner' then
    raise exception 'ERR_FORBIDDEN' using errcode = 'P0001';
  end if;
  if v_status <> 'pending' then
    raise exception 'ERR_COUPLE_NOT_ACTIVE' using errcode = 'P0001';
  end if;

  update public.invites
     set expires_at = public.app_now()
   where couple_id = v_couple_id and accepted_at is null and expires_at > public.app_now();
  v_inv := public.create_invite_row(v_couple_id, v_uid);
  return jsonb_build_object('invite', public.invite_json(v_inv));
end;
$$;

-- ---------------------------------------------------------------------
-- 1.3b peek_invite
-- A failed lookup returns {"error":"ERR_INVITE_INVALID"} instead of raising:
-- a raise would roll back the invite_attempts row and the rate limit
-- could never count (DECISIONS 2026-11-19).
-- ---------------------------------------------------------------------
create or replace function public.peek_invite(p_code text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_code text;
  v_inv public.invites;
  v_name text;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  if p_code is null or char_length(p_code) > 64 then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  perform public.assert_invite_not_rate_limited(v_uid);

  v_code := public.normalize_invite_code(p_code);
  select i.* into v_inv
  from public.invites i join public.couples c on c.id = i.couple_id
  where i.code = v_code and c.status = 'pending'
    and i.accepted_at is null and i.expires_at > public.app_now();
  if v_inv.id is null then
    insert into public.invite_attempts (user_id, success) values (v_uid, false);
    return jsonb_build_object('error', 'ERR_INVITE_INVALID');
  end if;
  if v_inv.created_by = v_uid then
    raise exception 'ERR_INVITE_OWN' using errcode = 'P0001';
  end if;

  select p.display_name into v_name from public.profiles p where p.id = v_inv.created_by;
  return jsonb_build_object('inviter_name', v_name, 'expires_at', v_inv.expires_at);
end;
$$;

-- ---------------------------------------------------------------------
-- 1.3 accept_invite (same failure convention as peek_invite)
-- ---------------------------------------------------------------------
create or replace function public.accept_invite(p_code text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := public.app_now();
  v_code text;
  v_inv public.invites;
  v_tokens int := (public.game_rules() ->> 'cover_tokens_per_month')::int;
  v_day date;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  if p_code is null or char_length(p_code) > 64 then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  perform public.assert_invite_not_rate_limited(v_uid);

  v_code := public.normalize_invite_code(p_code);
  select i.* into v_inv
  from public.invites i join public.couples c on c.id = i.couple_id
  where i.code = v_code and c.status = 'pending'
    and i.accepted_at is null and i.expires_at > v_now
  for update of i;
  if v_inv.id is null then
    insert into public.invite_attempts (user_id, success) values (v_uid, false);
    return jsonb_build_object('error', 'ERR_INVITE_INVALID');
  end if;
  if v_inv.created_by = v_uid then
    raise exception 'ERR_INVITE_OWN' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.couple_members m where m.user_id = v_uid and m.left_at is null) then
    raise exception 'ERR_ALREADY_IN_COUPLE' using errcode = 'P0001';
  end if;

  perform 1 from public.couples c where c.id = v_inv.couple_id for update;
  begin
    insert into public.couple_members (couple_id, user_id, role, cover_tokens)
    values (v_inv.couple_id, v_uid, 'partner', v_tokens);
  exception when unique_violation then
    raise exception 'ERR_ALREADY_IN_COUPLE' using errcode = 'P0001';
  end;
  update public.invites set accepted_by = v_uid, accepted_at = v_now where id = v_inv.id;
  update public.couples set status = 'active', activated_at = v_now where id = v_inv.couple_id;
  insert into public.invite_attempts (user_id, success) values (v_uid, true);

  -- K4: the member set changed, so open days are recomputed, forward only.
  update public.couple_days d
     set closes_at = greatest(d.closes_at, (select w.closes_at from public.day_window(d.couple_id, d.day) w)),
         rescue_ends_at = greatest(d.rescue_ends_at, (select w.rescue_ends_at from public.day_window(d.couple_id, d.day) w))
   where d.couple_id = v_inv.couple_id and d.status = 'open';

  -- Today's row (caller's local day) if missing.
  v_day := public.local_day(v_uid);
  insert into public.couple_days (couple_id, day, closes_at, rescue_ends_at)
  select v_inv.couple_id, v_day, w.closes_at, w.rescue_ends_at
  from public.day_window(v_inv.couple_id, v_day) w
  on conflict (couple_id, day) do nothing;

  insert into public.couple_events (couple_id, type, day) values (v_inv.couple_id, 'partner_joined', v_day);
  -- Push 'partner_joined' to the owner: enqueue_push arrives with part B.

  return jsonb_build_object(
    'couple', public.couple_json(v_inv.couple_id),
    'creature', (select to_jsonb(c) from public.creatures c where c.couple_id = v_inv.couple_id));
end;
$$;

-- ---------------------------------------------------------------------
-- 1.5 create_goal
-- ---------------------------------------------------------------------
create or replace function public.create_goal(
  p_kind public.goal_kind,
  p_title text,
  p_emoji text default null,
  p_verification public.verification_kind default 'honor',
  p_days_of_week smallint[] default '{1,2,3,4,5,6,7}',
  p_template_key text default null)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_couple_id uuid;
  v_status public.couple_status;
  v_title text;
  v_emoji text;
  v_days smallint[];
  v_limits jsonb;
  v_count int;
  v_goal public.goals;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  v_title := btrim(regexp_replace(coalesce(p_title, ''), '[[:cntrl:]]', '', 'g'));
  v_emoji := coalesce(nullif(btrim(p_emoji), ''), '⭐');
  if p_kind is null or p_verification is null or p_days_of_week is null
     or char_length(v_title) not between 1 and 60
     or char_length(v_emoji) > 8
     or char_length(p_template_key) > 64 then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  if exists (select 1 from unnest(p_days_of_week) d where d is null or d not between 1 and 7) then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  select coalesce(array_agg(distinct d order by d), '{}') into v_days from unnest(p_days_of_week) d;
  if cardinality(v_days) < 1 then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;

  v_couple_id := public.member_couple_id(v_uid);
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  select c.status into v_status from public.couples c where c.id = v_couple_id for update;
  if v_status not in ('pending', 'active', 'solo') then
    raise exception 'ERR_COUPLE_NOT_ACTIVE' using errcode = 'P0001';
  end if;

  -- GR-061: Free = 1+1 per member, Plus = 3+3 (a couple has Plus if any member has it).
  v_limits := public.game_rules() -> 'goal_limits' -> (case when public.couple_has_plus(v_couple_id) then 'plus' else 'free' end);
  if p_kind = 'shared' then
    select count(*) into v_count from public.goals g
     where g.couple_id = v_couple_id and g.kind = 'shared' and g.archived_at is null;
    if v_count >= (v_limits ->> 'shared')::int then
      raise exception 'ERR_GOAL_LIMIT' using errcode = 'P0001';
    end if;
  else
    select count(*) into v_count from public.goals g
     where g.couple_id = v_couple_id and g.kind = 'personal' and g.owner_id = v_uid and g.archived_at is null;
    if v_count >= (v_limits ->> 'personal')::int then
      raise exception 'ERR_GOAL_LIMIT' using errcode = 'P0001';
    end if;
  end if;

  insert into public.goals (couple_id, kind, owner_id, title, emoji, template_key, verification, days_of_week, position)
  values (v_couple_id, p_kind, case when p_kind = 'personal' then v_uid end, v_title, v_emoji,
          p_template_key, p_verification, v_days,
          (select coalesce(max(g.position), -1) + 1 from public.goals g
            where g.couple_id = v_couple_id and g.archived_at is null))
  returning * into v_goal;
  return jsonb_build_object('goal', to_jsonb(v_goal));
end;
$$;

-- Shared by update_goal / archive_goal: load + lock a goal the caller may edit.
create or replace function public.lock_editable_goal(p_uid uuid, p_goal_id uuid)
returns public.goals
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_couple_id uuid := public.member_couple_id(p_uid);
  v_goal public.goals;
begin
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  select g.* into v_goal from public.goals g
   where g.id = p_goal_id and g.couple_id = v_couple_id for update;
  if v_goal.id is null then
    raise exception 'ERR_GOAL_NOT_FOUND' using errcode = 'P0001';
  end if;
  if v_goal.kind = 'personal' and v_goal.owner_id is distinct from p_uid then
    raise exception 'ERR_FORBIDDEN' using errcode = 'P0001';
  end if;
  return v_goal;
end;
$$;
revoke all on function public.lock_editable_goal(uuid, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 1.6 update_goal (NULL argument = keep the current value)
-- ---------------------------------------------------------------------
create or replace function public.update_goal(
  p_goal_id uuid,
  p_title text default null,
  p_emoji text default null,
  p_days_of_week smallint[] default null,
  p_verification public.verification_kind default null)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_goal public.goals;
  v_title text;
  v_emoji text;
  v_days smallint[];
  v_verification public.verification_kind;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  if p_goal_id is null then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  v_goal := public.lock_editable_goal(v_uid, p_goal_id);
  if v_goal.archived_at is not null then
    raise exception 'ERR_GOAL_NOT_FOUND' using errcode = 'P0001';
  end if;

  v_title := case when p_title is null then v_goal.title
                  else btrim(regexp_replace(p_title, '[[:cntrl:]]', '', 'g')) end;
  v_emoji := case when p_emoji is null then v_goal.emoji else btrim(p_emoji) end;
  v_verification := coalesce(p_verification, v_goal.verification);
  if char_length(v_title) not between 1 and 60 or char_length(v_emoji) not between 1 and 8 then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  if p_days_of_week is null then
    v_days := v_goal.days_of_week;
  else
    if exists (select 1 from unnest(p_days_of_week) d where d is null or d not between 1 and 7) then
      raise exception 'ERR_VALIDATION' using errcode = 'P0001';
    end if;
    select coalesce(array_agg(distinct d order by d), '{}') into v_days from unnest(p_days_of_week) d;
    if cardinality(v_days) < 1 then
      raise exception 'ERR_VALIDATION' using errcode = 'P0001';
    end if;
  end if;
  -- GR-063: verification changes only while the goal has no check-ins.
  if v_verification <> v_goal.verification
     and exists (select 1 from public.goal_checkins k where k.goal_id = v_goal.id) then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;

  update public.goals
     set title = v_title, emoji = v_emoji, days_of_week = v_days, verification = v_verification
   where id = v_goal.id
  returning * into v_goal;
  return jsonb_build_object('goal', to_jsonb(v_goal));
end;
$$;

-- ---------------------------------------------------------------------
-- 1.7 archive_goal (idempotent)
-- ---------------------------------------------------------------------
create or replace function public.archive_goal(p_goal_id uuid)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_goal public.goals;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  if p_goal_id is null then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  v_goal := public.lock_editable_goal(v_uid, p_goal_id);
  if v_goal.archived_at is null then
    update public.goals set archived_at = public.app_now() where id = v_goal.id;
  end if;
  return jsonb_build_object('ok', true);
end;
$$;

-- ---------------------------------------------------------------------
-- 1.8 reorder_goals (ids outside the caller's couple are ignored)
-- ---------------------------------------------------------------------
create or replace function public.reorder_goals(p_ids uuid[])
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_couple_id uuid;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  if p_ids is null or cardinality(p_ids) > 50 then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  v_couple_id := public.member_couple_id(v_uid);
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;

  update public.goals g
     set position = o.pos
    from (select t.id, (row_number() over (order by min(t.n)))::int - 1 as pos
            from unnest(p_ids) with ordinality as t(id, n)
           group by t.id) o
   where g.id = o.id and g.couple_id = v_couple_id and g.archived_at is null;
  return jsonb_build_object('ok', true);
end;
$$;

-- ---------------------------------------------------------------------
-- 1.13 rename_creature
-- ---------------------------------------------------------------------
create or replace function public.rename_creature(p_name text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_couple_id uuid;
  v_name text;
  v_creature public.creatures;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  v_name := btrim(regexp_replace(coalesce(p_name, ''), '[[:cntrl:]]', '', 'g'));
  if char_length(v_name) not between 1 and 20 then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  v_couple_id := public.member_couple_id(v_uid);
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  update public.creatures set name = v_name, updated_at = public.app_now()
   where couple_id = v_couple_id
  returning * into v_creature;
  return jsonb_build_object('creature', to_jsonb(v_creature));
end;
$$;

-- ---------------------------------------------------------------------
-- 1.16 update_timezone (GR-005; existing couple_days are not recomputed)
-- ---------------------------------------------------------------------
create or replace function public.update_timezone(p_tz text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := public.app_now();
  v_cooldown int := (public.game_rules() ->> 'timezone_change_cooldown_hours')::int;
  v_profile public.profiles;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  if p_tz is null or not exists (select 1 from pg_catalog.pg_timezone_names n where n.name = p_tz) then
    raise exception 'ERR_TZ_INVALID' using errcode = 'P0001';
  end if;
  select p.* into v_profile from public.profiles p where p.id = v_uid for update;
  if v_profile.id is null then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  if v_profile.timezone = p_tz then
    return jsonb_build_object('timezone', v_profile.timezone);
  end if;
  if v_profile.timezone_changed_at is not null
     and v_now < v_profile.timezone_changed_at + make_interval(hours => v_cooldown) then
    raise exception 'ERR_TZ_COOLDOWN' using errcode = 'P0001';
  end if;
  update public.profiles set timezone = p_tz, timezone_changed_at = v_now where id = v_uid;
  return jsonb_build_object('timezone', p_tz);
end;
$$;

-- ---------------------------------------------------------------------
-- Grants: RPCs only (revoke all + grant authenticated)
-- ---------------------------------------------------------------------
revoke all on function public.create_couple()                    from public, anon, authenticated;
revoke all on function public.regenerate_invite()                from public, anon, authenticated;
revoke all on function public.peek_invite(text)                  from public, anon, authenticated;
revoke all on function public.accept_invite(text)                from public, anon, authenticated;
revoke all on function public.create_goal(public.goal_kind, text, text, public.verification_kind, smallint[], text)
                                                                  from public, anon, authenticated;
revoke all on function public.update_goal(uuid, text, text, smallint[], public.verification_kind)
                                                                  from public, anon, authenticated;
revoke all on function public.archive_goal(uuid)                 from public, anon, authenticated;
revoke all on function public.reorder_goals(uuid[])              from public, anon, authenticated;
revoke all on function public.rename_creature(text)              from public, anon, authenticated;
revoke all on function public.update_timezone(text)              from public, anon, authenticated;

grant execute on function public.create_couple()                 to authenticated;
grant execute on function public.regenerate_invite()             to authenticated;
grant execute on function public.peek_invite(text)               to authenticated;
grant execute on function public.accept_invite(text)             to authenticated;
grant execute on function public.create_goal(public.goal_kind, text, text, public.verification_kind, smallint[], text)
                                                                  to authenticated;
grant execute on function public.update_goal(uuid, text, text, smallint[], public.verification_kind)
                                                                  to authenticated;
grant execute on function public.archive_goal(uuid)              to authenticated;
grant execute on function public.reorder_goals(uuid[])           to authenticated;
grant execute on function public.rename_creature(text)           to authenticated;
grant execute on function public.update_timezone(text)           to authenticated;
