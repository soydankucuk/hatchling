-- =====================================================================
-- Hatchling: core functions, part B2 (docs/05 §1.10-1.18, §2; docs/03 §5-7b, §9)
-- send_nudge, mark_nudges_read, use_cover_token, pause_couple, resume_couple,
-- archive_couple, get_home_state, get_memory, get_memory_for_couple, list_past_couples.
-- Not here: process_day_closures, enqueue_morning_reminders, refresh_cover_tokens, cron.
-- Rules: security definer, search_path pinned, errors 'ERR_*' with P0001,
-- numbers from game_rules(), time from app_now(). RPCs: grant authenticated only.
-- =====================================================================

-- ISO-8601 UTC text ("2026-11-20T09:12:44Z") for the home state (docs/05 §2).
create or replace function public.iso_utc(p_ts timestamptz)
returns text
language sql immutable
set search_path = public, pg_temp
as $$ select to_char(p_ts at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'); $$;
revoke all on function public.iso_utc(timestamptz) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 1.10 send_nudge (GR-070) -> {nudge, push_delivered}
-- The nudge day is the recipient's local day. The row is always written;
-- push_delivered=false when the engagement cap / opt-outs drop the push.
-- ---------------------------------------------------------------------
create or replace function public.send_nudge(p_goal_id uuid, p_sticker_key text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_couple_id uuid;
  v_couple public.couples;
  v_goal public.goals;
  v_partner uuid;
  v_pday date;
  v_nudge public.nudges;
  v_sender text;
  v_name text;
  v_delivered boolean;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  if p_goal_id is null or p_sticker_key is null
     or p_sticker_key not in ('cheer', 'hug', 'you_got_this', 'miss_you', 'proud') then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;

  v_couple_id := public.member_couple_id(v_uid);
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  select c.* into v_couple from public.couples c where c.id = v_couple_id for update;
  if v_couple.status <> 'active'
     or (v_couple.paused_until is not null and v_couple.paused_until >= public.local_day(v_uid)) then
    raise exception 'ERR_COUPLE_NOT_ACTIVE' using errcode = 'P0001';
  end if;

  select m.user_id into v_partner from public.couple_members m
   where m.couple_id = v_couple_id and m.left_at is null and m.user_id <> v_uid limit 1;
  if v_partner is null then
    raise exception 'ERR_COUPLE_NOT_ACTIVE' using errcode = 'P0001';
  end if;

  select g.* into v_goal from public.goals g
   where g.id = p_goal_id and g.couple_id = v_couple_id and g.archived_at is null;
  if v_goal.id is null then
    raise exception 'ERR_GOAL_NOT_FOUND' using errcode = 'P0001';
  end if;
  if v_goal.kind = 'personal' and v_goal.owner_id <> v_partner then
    raise exception 'ERR_FORBIDDEN' using errcode = 'P0001';
  end if;

  v_pday := public.local_day(v_partner);
  if not (extract(isodow from v_pday)::smallint = any (v_goal.days_of_week)) then
    raise exception 'ERR_GOAL_NOT_SCHEDULED' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.goal_checkins k
             where k.goal_id = v_goal.id and k.user_id = v_partner and k.local_day = v_pday) then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';   -- already done today
  end if;
  if exists (select 1 from public.nudges n
            where n.from_user = v_uid and n.goal_id = v_goal.id and n.local_day = v_pday) then
    raise exception 'ERR_NUDGE_LIMIT' using errcode = 'P0001';
  end if;

  begin
    insert into public.nudges (couple_id, from_user, to_user, goal_id, sticker_key, local_day, created_at)
    values (v_couple_id, v_uid, v_partner, v_goal.id, p_sticker_key, v_pday, public.app_now())
    returning * into v_nudge;
  exception when unique_violation then
    raise exception 'ERR_NUDGE_LIMIT' using errcode = 'P0001';
  end;

  select p.display_name into v_sender from public.profiles p where p.id = v_uid;
  select coalesce(cr.name, 'Your creature') into v_name from public.creatures cr where cr.couple_id = v_couple_id;
  v_delivered := public.enqueue_push(v_partner, v_couple_id, 'nudge', coalesce(v_name, 'Your creature'),
    coalesce(v_sender, 'Your partner') || ' sent you a nudge.',
    jsonb_build_object('deeplink', 'hatchling://home'),
    'nudge:' || v_goal.id::text, 'nudge:' || v_nudge.id::text);

  return jsonb_build_object('nudge', to_jsonb(v_nudge), 'push_delivered', v_delivered);
end;
$$;
revoke all on function public.send_nudge(uuid, text) from public, anon, authenticated;
grant execute on function public.send_nudge(uuid, text) to authenticated;

-- ---------------------------------------------------------------------
-- 1.11 mark_nudges_read
-- ---------------------------------------------------------------------
create or replace function public.mark_nudges_read()
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  update public.nudges set read_at = public.app_now() where to_user = v_uid and read_at is null;
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function public.mark_nudges_read() from public, anon, authenticated;
grant execute on function public.mark_nudges_read() to authenticated;

-- ---------------------------------------------------------------------
-- 1.12 use_cover_token (GR-032, T-GR-004) -> {day, tokens_left}
-- Only the member who DID check in can cover, inside the rescue window.
-- ---------------------------------------------------------------------
create or replace function public.use_cover_token(p_day date)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := public.app_now();
  v_couple_id uuid;
  v_couple public.couples;
  v_cd public.couple_days;
  v_tokens int;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  if p_day is null then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  v_couple_id := public.member_couple_id(v_uid);
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  select c.* into v_couple from public.couples c where c.id = v_couple_id for update;
  if v_couple.status <> 'active' then
    raise exception 'ERR_COUPLE_NOT_ACTIVE' using errcode = 'P0001';
  end if;

  select d.* into v_cd from public.couple_days d
   where d.couple_id = v_couple_id and d.day = p_day for update;
  if v_cd.couple_id is null or v_cd.status <> 'partial_rescuable' or v_now >= v_cd.rescue_ends_at then
    raise exception 'ERR_NOT_RESCUABLE' using errcode = 'P0001';
  end if;
  if not (v_uid = any (v_cd.done_user_ids)) then
    raise exception 'ERR_CANNOT_COVER_SELF' using errcode = 'P0001';
  end if;
  select m.cover_tokens into v_tokens from public.couple_members m
   where m.couple_id = v_couple_id and m.user_id = v_uid for update;
  if coalesce(v_tokens, 0) <= 0 then
    raise exception 'ERR_NO_COVER_TOKENS' using errcode = 'P0001';
  end if;

  update public.couple_members set cover_tokens = cover_tokens - 1
   where couple_id = v_couple_id and user_id = v_uid
  returning cover_tokens into v_tokens;
  update public.couple_days set status = 'covered', covered_by = v_uid
   where couple_id = v_couple_id and day = p_day
  returning * into v_cd;
  insert into public.couple_events (couple_id, type, day, payload)
  values (v_couple_id, 'covered', p_day, jsonb_build_object('by', v_uid));
  perform public.recompute_streak(v_couple_id);
  perform public.wake_creature(v_couple_id, p_day);

  return jsonb_build_object('day', to_jsonb(v_cd), 'tokens_left', v_tokens);
end;
$$;
revoke all on function public.use_cover_token(date) from public, anon, authenticated;
grant execute on function public.use_cover_token(date) to authenticated;

-- ---------------------------------------------------------------------
-- 1.14 pause_couple / resume_couple (GR-055) -> {couple}
-- "N days" includes today: ends_on = today + N - 1 (caller's local today).
-- ---------------------------------------------------------------------
create or replace function public.pause_couple(p_days int)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_pause jsonb := public.game_rules() -> 'pause';
  v_couple_id uuid;
  v_couple public.couples;
  v_today date;
  v_end date;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  if p_days is null or p_days < 1 or p_days > (v_pause ->> 'max_days')::int then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  v_couple_id := public.member_couple_id(v_uid);
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  select c.* into v_couple from public.couples c where c.id = v_couple_id for update;
  v_today := public.local_day(v_uid);
  v_end := v_today + p_days - 1;

  if v_couple.paused_until is not null and v_couple.paused_until >= v_today then
    raise exception 'ERR_ALREADY_PAUSED' using errcode = 'P0001';
  end if;
  if (select count(*) from public.couple_pauses p
       where p.couple_id = v_couple_id and p.starts_on > v_today - 90) >= (v_pause ->> 'max_per_90_days')::int then
    raise exception 'ERR_PAUSE_LIMIT' using errcode = 'P0001';
  end if;

  insert into public.couple_pauses (couple_id, starts_on, ends_on, created_by, created_at)
  values (v_couple_id, v_today, v_end, v_uid, public.app_now());
  update public.couples set paused_until = v_end where id = v_couple_id;

  -- today's row: open -> paused (a complete day stays complete); create it if missing
  insert into public.couple_days (couple_id, day, status, closes_at, rescue_ends_at)
  select v_couple_id, v_today, 'paused', w.closes_at, w.rescue_ends_at
  from public.day_window(v_couple_id, v_today) w
  on conflict (couple_id, day) do nothing;
  update public.couple_days set status = 'paused'
   where couple_id = v_couple_id and day = v_today and status = 'open';

  insert into public.couple_events (couple_id, type, day, payload)
  values (v_couple_id, 'paused', v_today, jsonb_build_object('days', p_days, 'ends_on', v_end));

  return jsonb_build_object('couple', public.couple_json(v_couple_id));
end;
$$;
revoke all on function public.pause_couple(int) from public, anon, authenticated;
grant execute on function public.pause_couple(int) to authenticated;

-- Ends the break early: the pause row is shortened to yesterday (it cannot be
-- shorter than its first day), paused_until is cleared, later paused days reopen.
create or replace function public.resume_couple()
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_couple_id uuid;
  v_couple public.couples;
  v_today date;
  v_pause public.couple_pauses;
  v_end date;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  v_couple_id := public.member_couple_id(v_uid);
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  select c.* into v_couple from public.couples c where c.id = v_couple_id for update;
  v_today := public.local_day(v_uid);
  if v_couple.paused_until is null or v_couple.paused_until < v_today then
    raise exception 'ERR_NOT_PAUSED' using errcode = 'P0001';
  end if;

  select p.* into v_pause from public.couple_pauses p
   where p.couple_id = v_couple_id and p.ends_on >= v_today
   order by p.starts_on desc limit 1;
  v_end := greatest(v_today - 1, coalesce(v_pause.starts_on, v_today - 1));
  if v_pause.id is not null then
    update public.couple_pauses set ends_on = least(ends_on, v_end) where id = v_pause.id;
  end if;
  update public.couples set paused_until = null where id = v_couple_id;
  update public.couple_days set status = 'open'
   where couple_id = v_couple_id and status = 'paused' and day > v_end;
  insert into public.couple_events (couple_id, type, day) values (v_couple_id, 'resumed', v_today);

  return jsonb_build_object('couple', public.couple_json(v_couple_id));
end;
$$;
revoke all on function public.resume_couple() from public, anon, authenticated;
grant execute on function public.resume_couple() to authenticated;

-- ---------------------------------------------------------------------
-- 1.15 archive_couple -> {ok:true}
-- Either member. Unsent pushes of the couple are deleted; unused invites expire.
-- ---------------------------------------------------------------------
create or replace function public.archive_couple()
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := public.app_now();
  v_couple_id uuid;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  v_couple_id := public.member_couple_id(v_uid);
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  perform 1 from public.couples c where c.id = v_couple_id for update;

  update public.couples set status = 'archived', archived_at = v_now where id = v_couple_id;
  update public.couple_members set left_at = v_now where couple_id = v_couple_id and left_at is null;
  update public.invites set expires_at = v_now
   where couple_id = v_couple_id and accepted_at is null and expires_at > v_now;
  insert into public.couple_events (couple_id, type, day)
  values (v_couple_id, 'retired', (v_now at time zone (select p.timezone from public.profiles p where p.id = v_uid))::date);
  delete from public.push_outbox where couple_id = v_couple_id and sent_at is null;

  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function public.archive_couple() from public, anon, authenticated;
grant execute on function public.archive_couple() to authenticated;

-- ---------------------------------------------------------------------
-- 1.4 / §2 get_home_state: one round trip for Home and the widget.
-- Read-only. A caller without a (non-archived) couple still gets me + config.
-- ---------------------------------------------------------------------
create or replace function public.get_home_state()
returns jsonb
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := public.app_now();
  v_rules jsonb := public.game_rules();
  v_profile public.profiles;
  v_couple_id uuid;
  v_couple public.couples;
  v_member public.couple_members;
  v_partner public.profiles;
  v_creature public.creatures;
  v_has_plus boolean := false;
  v_day date;
  v_pday date;
  v_row public.couple_days;
  v_status text;
  v_closes timestamptz;
  v_present int;
  v_done int;
  v_mood text;
  v_next int;
  v_prev int;
  v_locked boolean;
  v_limits jsonb;
  v_goals jsonb;
  v_pgoals jsonb;
  v_rescue jsonb;
  v_invite jsonb;
  v_me jsonb;
  v_config jsonb := jsonb_build_object('stage_thresholds', v_rules -> 'stage_thresholds',
                                       'free_max_stage', (v_rules ->> 'free_max_stage')::int);
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  select p.* into v_profile from public.profiles p where p.id = v_uid;
  v_day := public.local_day(v_uid);
  v_couple_id := public.member_couple_id(v_uid);

  if v_couple_id is null then
    return jsonb_build_object(
      'server_time', public.iso_utc(v_now),
      'me', jsonb_build_object('id', v_uid, 'display_name', v_profile.display_name, 'timezone', v_profile.timezone,
              'avatar_color', v_profile.avatar_color, 'local_day', v_day, 'cover_tokens', 0, 'has_plus', public.user_has_plus(v_uid)),
      'partner', null, 'couple', null, 'creature', null, 'pending_invite', null, 'today', null,
      'partner_goals_today', '[]'::jsonb, 'rescue', null, 'unread_nudges', '[]'::jsonb,
      'limits', jsonb_build_object('personal_goals_max', (v_rules #>> '{goal_limits,free,personal}')::int,
                                   'shared_goals_max', (v_rules #>> '{goal_limits,free,shared}')::int,
                                   'personal_used', 0, 'shared_used', 0),
      'config', v_config);
  end if;

  select c.* into v_couple from public.couples c where c.id = v_couple_id;
  select m.* into v_member from public.couple_members m where m.couple_id = v_couple_id and m.user_id = v_uid;
  select p.* into v_partner from public.couple_members m join public.profiles p on p.id = m.user_id
   where m.couple_id = v_couple_id and m.left_at is null and m.user_id <> v_uid limit 1;
  select cr.* into v_creature from public.creatures cr where cr.couple_id = v_couple_id;
  v_has_plus := public.couple_has_plus(v_couple_id);
  v_pday := case when v_partner.id is not null then public.local_day(v_partner.id) end;

  v_me := jsonb_build_object('id', v_uid, 'display_name', v_profile.display_name, 'timezone', v_profile.timezone,
            'avatar_color', v_profile.avatar_color, 'local_day', v_day, 'cover_tokens', v_member.cover_tokens,
            'has_plus', v_has_plus);

  -- today's row (my local day); without a row, read as open (or paused inside a break)
  select d.* into v_row from public.couple_days d where d.couple_id = v_couple_id and d.day = v_day;
  if v_row.couple_id is not null then
    v_status := v_row.status::text;
    v_closes := v_row.closes_at;
  else
    v_status := case when exists (select 1 from public.couple_pauses p
                                  where p.couple_id = v_couple_id and v_day between p.starts_on and p.ends_on)
                     then 'paused' else 'open' end;
    select w.closes_at into v_closes from public.day_window(v_couple_id, v_day) w;
  end if;

  -- mood (GR §9)
  select count(*), count(*) filter (where m.user_id = any (coalesce(v_row.done_user_ids, '{}')))
    into v_present, v_done
  from public.couple_members m where m.couple_id = v_couple_id and m.left_at is null;
  v_mood := case when v_creature.stage = 0 then 'egg'
                 when v_creature.state = 'sleepy' then 'sleepy'
                 when v_status = 'complete' then 'celebrating'
                 when v_done = 1 and v_present > 1 then 'waiting'
                 else 'happy' end;

  select (select t.xp from jsonb_to_recordset(v_rules -> 'stage_thresholds') t(stage int, xp int) where t.stage = v_creature.stage + 1),
         coalesce((select t.xp from jsonb_to_recordset(v_rules -> 'stage_thresholds') t(stage int, xp int) where t.stage = v_creature.stage), 0)
    into v_next, v_prev;
  v_locked := not v_has_plus and v_creature.stage >= (v_rules ->> 'free_max_stage')::int
    and exists (select 1 from jsonb_to_recordset(v_rules -> 'stage_thresholds') t(stage int, xp int)
                where t.stage = (v_rules ->> 'free_max_stage')::int + 1 and t.xp <= v_creature.xp);

  -- goals for my local day: shared + mine; partner check-ins matched on MY day label (GR-002)
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', g.id, 'kind', g.kind, 'title', g.title, 'emoji', g.emoji, 'verification', g.verification,
           'owner_id', g.owner_id,
           'me_checked_in', mk.id is not null,
           'partner_checked_in', pk.id is not null,
           'my_checkin', case when mk.id is not null
              then jsonb_build_object('id', mk.id, 'xp_awarded', mk.xp_awarded, 'proof_path', mk.proof_path) end,
           'partner_checkin', case when pk.id is not null and pk.created_at >= v_member.joined_at
              then jsonb_build_object('id', pk.id, 'proof_path', pk.proof_path) end,
           'nudged_today', v_pday is not null and exists (
              select 1 from public.nudges n where n.from_user = v_uid and n.goal_id = g.id and n.local_day = v_pday))
         order by g.position, g.created_at), '[]'::jsonb)
    into v_goals
  from public.goals g
  left join lateral (select k.* from public.goal_checkins k
                     where k.goal_id = g.id and k.user_id = v_uid and k.local_day = v_day) mk on true
  left join lateral (select k.* from public.goal_checkins k
                     where k.goal_id = g.id and k.user_id = v_partner.id and k.local_day = v_day) pk on true
  where g.couple_id = v_couple_id and g.archived_at is null
    and (g.kind = 'shared' or g.owner_id = v_uid)
    and extract(isodow from v_day)::smallint = any (g.days_of_week);

  -- partner's personal goals, scheduled and counted on the partner's own local day
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', g.id, 'title', g.title, 'emoji', g.emoji, 'verification', g.verification,
           'partner_checked_in', exists (select 1 from public.goal_checkins k
                                         where k.goal_id = g.id and k.user_id = v_partner.id and k.local_day = v_pday),
           'nudged_today', exists (select 1 from public.nudges n
                                   where n.from_user = v_uid and n.goal_id = g.id and n.local_day = v_pday))
         order by g.position, g.created_at), '[]'::jsonb)
    into v_pgoals
  from public.goals g
  where v_partner.id is not null and g.couple_id = v_couple_id and g.archived_at is null
    and g.kind = 'personal' and g.owner_id = v_partner.id
    and extract(isodow from v_pday)::smallint = any (g.days_of_week);

  select jsonb_build_object('day', d.day, 'rescue_ends_at', public.iso_utc(d.rescue_ends_at),
           'who_missed', case when v_uid = any (d.done_user_ids) then 'partner' else 'me' end)
    into v_rescue
  from public.couple_days d
  where d.couple_id = v_couple_id and d.status = 'partial_rescuable' and d.rescue_ends_at > v_now
  order by d.day desc limit 1;

  if v_couple.status = 'pending' then
    select jsonb_build_object('code', i.code, 'url', public.invite_json(i) ->> 'url', 'expires_at', public.iso_utc(i.expires_at))
      into v_invite
    from public.invites i
    where i.couple_id = v_couple_id and i.accepted_at is null and i.expires_at > v_now
    order by i.created_at desc limit 1;
  end if;

  v_limits := v_rules #> array['goal_limits', case when v_has_plus then 'plus' else 'free' end];

  return jsonb_build_object(
    'server_time', public.iso_utc(v_now),
    'me', v_me,
    'partner', case when v_partner.id is not null then jsonb_build_object(
        'id', v_partner.id, 'display_name', v_partner.display_name, 'timezone', v_partner.timezone,
        'avatar_color', v_partner.avatar_color, 'local_day', v_pday,
        'local_time', to_char(v_now at time zone v_partner.timezone, 'HH24:MI')) end,
    'couple', jsonb_build_object('id', v_couple.id, 'status', v_couple.status, 'paused_until', v_couple.paused_until,
        'current_streak', v_couple.current_streak, 'best_streak', v_couple.best_streak,
        'activated_at', v_couple.activated_at),
    'creature', jsonb_build_object('name', v_creature.name, 'species', v_creature.species, 'stage', v_creature.stage,
        'xp', v_creature.xp, 'state', v_creature.state, 'mood', v_mood, 'next_stage_xp', v_next,
        'prev_stage_xp', v_prev, 'stage_locked_by_plus', v_locked),
    'pending_invite', v_invite,
    'today', jsonb_build_object('day', v_day, 'status', v_status, 'closes_at', public.iso_utc(v_closes),
        'me_done', v_uid = any (coalesce(v_row.done_user_ids, '{}')),
        'partner_done', v_partner.id is not null and v_partner.id = any (coalesce(v_row.done_user_ids, '{}')),
        'goals', v_goals),
    'partner_goals_today', v_pgoals,
    'rescue', v_rescue,
    'unread_nudges', (select coalesce(jsonb_agg(jsonb_build_object(
          'id', n.id, 'goal_id', n.goal_id, 'sticker_key', n.sticker_key, 'from_name', p.display_name,
          'created_at', public.iso_utc(n.created_at)) order by n.created_at desc), '[]'::jsonb)
        from public.nudges n join public.profiles p on p.id = n.from_user
        where n.to_user = v_uid and n.read_at is null),
    'limits', jsonb_build_object(
        'personal_goals_max', (v_limits ->> 'personal')::int, 'shared_goals_max', (v_limits ->> 'shared')::int,
        'personal_used', (select count(*) from public.goals g where g.couple_id = v_couple_id and g.archived_at is null
                          and g.kind = 'personal' and g.owner_id = v_uid),
        'shared_used', (select count(*) from public.goals g where g.couple_id = v_couple_id and g.archived_at is null
                        and g.kind = 'shared')),
    'config', v_config);
end;
$$;
revoke all on function public.get_home_state() from public, anon, authenticated;
grant execute on function public.get_home_state() to authenticated;

-- ---------------------------------------------------------------------
-- 1.17 Memory. memory_page is the shared worker (no grant): events plus proof
-- check-ins the caller may see (created at/after joining, or their own).
-- Cursor = created_at, strictly older. A page never splits rows that share one
-- created_at (e.g. events of one transaction): it may exceed p_limit slightly.
-- ---------------------------------------------------------------------
create or replace function public.memory_page(p_uid uuid, p_couple_id uuid, p_cursor timestamptz, p_limit int)
returns jsonb
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_joined timestamptz;
  v_limit int := coalesce(p_limit, 30);
  v_items jsonb;
  v_next timestamptz;
begin
  if p_couple_id is null or v_limit < 1 or v_limit > 100 then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  select m.joined_at into v_joined from public.couple_members m
   where m.couple_id = p_couple_id and m.user_id = p_uid;
  if v_joined is null then
    raise exception 'ERR_FORBIDDEN' using errcode = 'P0001';
  end if;

  with r as (
    select 'event' as kind, e.id, e.created_at, e.day, e.type::text as event_type, e.payload, null::jsonb as checkin
      from public.couple_events e
     where e.couple_id = p_couple_id and e.created_at >= v_joined and (p_cursor is null or e.created_at < p_cursor)
    union all
    select 'proof', k.id, k.created_at, k.local_day, null, null,
           jsonb_build_object('goal_title', g.title, 'emoji', g.emoji, 'user_id', k.user_id,
                              'proof_path', k.proof_path, 'note', k.note)
      from public.goal_checkins k join public.goals g on g.id = k.goal_id
     where k.couple_id = p_couple_id and k.proof_path is not null
       and (k.user_id = p_uid or k.created_at >= v_joined) and (p_cursor is null or k.created_at < p_cursor)
  ), c as (
    select r.created_at as cut from r order by r.created_at desc, r.id desc offset v_limit - 1 limit 1
  ), page as (
    select r.* from r where not exists (select 1 from c) or r.created_at >= (select cut from c)
  )
  select coalesce(jsonb_agg(
           jsonb_build_object('kind', pg.kind, 'id', pg.id, 'created_at', pg.created_at, 'day', pg.day)
           || case when pg.kind = 'event'
                   then jsonb_build_object('event_type', pg.event_type, 'payload', pg.payload)
                   else jsonb_build_object('checkin', pg.checkin) end
           order by pg.created_at desc, pg.id desc), '[]'::jsonb),
         case when exists (select 1 from c) and exists (select 1 from r where r.created_at < (select cut from c))
              then (select min(pg2.created_at) from page pg2) end
    into v_items, v_next
  from page pg;

  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end;
$$;
revoke all on function public.memory_page(uuid, uuid, timestamptz, int) from public, anon, authenticated;

create or replace function public.get_memory(p_cursor timestamptz default null, p_limit int default 30)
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
  v_couple_id := public.member_couple_id(v_uid);
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  return public.memory_page(v_uid, v_couple_id, p_cursor, p_limit);
end;
$$;
revoke all on function public.get_memory(timestamptz, int) from public, anon, authenticated;
grant execute on function public.get_memory(timestamptz, int) to authenticated;

-- Any couple the caller is (or was) a member of, archived ones included.
create or replace function public.get_memory_for_couple(
  p_couple_id uuid, p_cursor timestamptz default null, p_limit int default 30)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  return public.memory_page(v_uid, p_couple_id, p_cursor, p_limit);
end;
$$;
revoke all on function public.get_memory_for_couple(uuid, timestamptz, int) from public, anon, authenticated;
grant execute on function public.get_memory_for_couple(uuid, timestamptz, int) to authenticated;

-- ---------------------------------------------------------------------
-- 1.18 list_past_couples -> [{couple_id, archived_at, creature:{name, stage}, best_streak}]
-- ---------------------------------------------------------------------
create or replace function public.list_past_couples()
returns jsonb
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'couple_id', c.id, 'archived_at', c.archived_at,
             'creature', jsonb_build_object('name', cr.name, 'stage', cr.stage),
             'best_streak', c.best_streak) order by c.archived_at desc, c.id)
    from public.couple_members m
    join public.couples c on c.id = m.couple_id
    left join public.creatures cr on cr.couple_id = c.id
    where m.user_id = v_uid and c.status = 'archived'), '[]'::jsonb);
end;
$$;
revoke all on function public.list_past_couples() from public, anon, authenticated;
grant execute on function public.list_past_couples() to authenticated;
