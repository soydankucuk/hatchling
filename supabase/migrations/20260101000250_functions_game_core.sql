-- =====================================================================
-- Hatchling: core functions, part B1 (docs/05 §1.9, §1.20; docs/03 §2-§5, §8)
-- enqueue_push, recompute_streak, apply_stage_logic, submit_checkin, and
-- accept_invite re-created with the partner_joined push.
-- Not here (part B2): send_nudge, mark_nudges_read, use_cover_token, pauses,
-- archive_couple, get_home_state, memory, list_past_couples.
-- Rules: security definer, search_path pinned, errors 'ERR_*' with P0001,
-- numbers from game_rules(), time from app_now().
-- =====================================================================

-- Config: milestone pushes are capped per local day (GR-081: "at most 2").
update public.app_config
   set value = jsonb_set(value, '{push,max_milestone_per_local_day}', '2'), updated_at = public.app_now()
 where key = 'game_rules' and not (value -> 'push' ? 'max_milestone_per_local_day');

-- ---------------------------------------------------------------------
-- enqueue_push (GR-080..083). Returns true if a row was written.
-- Order: opt-out -> pause -> quiet hours (send_after) -> daily caps -> dedupe.
-- Silent 'refresh' skips caps and quiet hours; one per recipient per minute.
-- local_day of a row = recipient-local day of its send_after (delivery day).
-- ---------------------------------------------------------------------
create or replace function public.enqueue_push(
  p_user uuid, p_couple_id uuid, p_type text, p_title text, p_body text,
  p_payload jsonb default '{}'::jsonb, p_collapse text default null, p_dedupe text default null)
returns boolean
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_now timestamptz := public.app_now();
  v_push jsonb := public.game_rules() -> 'push';
  v_profile public.profiles;
  v_engagement boolean;
  v_send_after timestamptz := v_now;
  v_local timestamp;
  v_qs time := (v_push ->> 'quiet_start')::time;
  v_qe time := (v_push ->> 'quiet_end')::time;
  v_day date;
  v_dedupe text := p_dedupe;
  v_count int;
  v_rows int;
begin
  if p_user is null or p_type is null or p_title is null or p_body is null
     or p_type not in ('nudge', 'partner_checked_in', 'morning_reminder', 'hatched', 'evolved',
                       'rescue_available', 'partner_joined', 'fell_asleep', 'refresh') then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  select p.* into v_profile from public.profiles p where p.id = p_user;
  if v_profile.id is null then
    return false;
  end if;
  v_engagement := p_type in ('nudge', 'partner_checked_in', 'morning_reminder');
  v_local := v_now at time zone v_profile.timezone;

  -- GR-083 opt-outs
  if (p_type = 'partner_checked_in' and not v_profile.notif_partner_enabled)
     or (p_type = 'morning_reminder' and not v_profile.notif_morning_enabled) then
    return false;
  end if;
  -- GR-055: no engagement pushes during a break
  if v_engagement and p_couple_id is not null and exists (
       select 1 from public.couples c
       where c.id = p_couple_id and c.paused_until is not null and c.paused_until >= v_local::date) then
    return false;
  end if;

  if p_type = 'refresh' then
    v_dedupe := coalesce(p_dedupe, 'refresh:' || p_user::text || ':' || to_char(v_now at time zone 'UTC', 'YYYYMMDDHH24MI'));
  elsif (v_qs > v_qe and (v_local::time >= v_qs or v_local::time < v_qe))
     or (v_qs <= v_qe and v_local::time >= v_qs and v_local::time < v_qe) then
    -- GR-082: hold until the end of quiet hours
    v_send_after := ((case when v_local::time < v_qe then v_local::date else v_local::date + 1 end) + v_qe)
                    at time zone v_profile.timezone;
  end if;
  v_day := (v_send_after at time zone v_profile.timezone)::date;

  -- GR-081 caps
  if v_engagement then
    select count(*) into v_count from public.push_outbox o
     where o.user_id = p_user and o.engagement and o.local_day = v_day;
    if v_count >= (v_push ->> 'max_engagement_per_local_day')::int then
      return false;
    end if;
  elsif p_type <> 'refresh' then
    select count(*) into v_count from public.push_outbox o
     where o.user_id = p_user and not o.engagement and o.type <> 'refresh' and o.local_day = v_day;
    if v_count >= (v_push ->> 'max_milestone_per_local_day')::int then
      return false;
    end if;
  end if;

  insert into public.push_outbox (user_id, couple_id, type, engagement, title, body, payload,
                                  collapse_id, dedupe_key, local_day, send_after)
  values (p_user, p_couple_id, p_type, v_engagement, p_title, p_body, coalesce(p_payload, '{}'::jsonb),
          p_collapse, v_dedupe, v_day, v_send_after)
  on conflict do nothing;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$$;
revoke all on function public.enqueue_push(uuid, uuid, text, text, text, jsonb, text, text) from public, anon, authenticated;
grant execute on function public.enqueue_push(uuid, uuid, text, text, text, jsonb, text, text) to service_role;

-- Same push to every present member of a couple.
create or replace function public.enqueue_push_couple(
  p_couple_id uuid, p_type text, p_title text, p_body text,
  p_payload jsonb, p_collapse text, p_dedupe text)
returns void
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  r record;
begin
  for r in select m.user_id from public.couple_members m
           where m.couple_id = p_couple_id and m.left_at is null loop
    perform public.enqueue_push(r.user_id, p_couple_id, p_type, p_title, p_body, p_payload,
                                p_collapse, p_dedupe || ':' || r.user_id::text);
  end loop;
end;
$$;
revoke all on function public.enqueue_push_couple(uuid, text, text, text, jsonb, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- wake_creature (GR-051): sleepy -> awake + event; used by complete/covered days.
-- ---------------------------------------------------------------------
create or replace function public.wake_creature(p_couple_id uuid, p_day date default null)
returns void
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  update public.creatures
     set state = 'awake', updated_at = public.app_now()
   where couple_id = p_couple_id and state = 'sleepy';
  if found then
    insert into public.couple_events (couple_id, type, day) values (p_couple_id, 'woke_up', p_day);
  end if;
end;
$$;
revoke all on function public.wake_creature(uuid, date) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- recompute_streak (GR-035, GR-036, GR-050). Idempotent. Internal.
-- Scan newest -> oldest. Counted: complete, covered. Skipped (neither counted
-- nor breaking): paused, open, partial_rescuable. Break: missed, or a missing
-- calendar day between two rows (the processor will mark it missed).
-- ---------------------------------------------------------------------
create or replace function public.recompute_streak(p_couple_id uuid)
returns void
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_rules jsonb := public.game_rules();
  v_best int;
  r record;
  v_prev_day date;
  v_counting boolean := true;
  v_missed_counting boolean := true;
  v_streak int := 0;
  v_missed int := 0;
  v_last date;
  v_last_missed date;
  v_creature public.creatures;
  v_name text;
begin
  select c.best_streak into v_best from public.couples c where c.id = p_couple_id for update;
  if not found then
    return;
  end if;

  for r in select d.day, d.status from public.couple_days d where d.couple_id = p_couple_id order by d.day desc loop
    if v_prev_day is not null and v_prev_day - r.day > 1 then
      v_counting := false;
      v_missed_counting := false;
    end if;
    v_prev_day := r.day;

    if r.status in ('complete', 'covered') then
      v_last := coalesce(v_last, r.day);
      v_missed_counting := false;
      if v_counting then
        v_streak := v_streak + 1;
      end if;
    elsif r.status = 'missed' then
      v_counting := false;
      if v_missed_counting then
        v_missed := v_missed + 1;
        v_last_missed := coalesce(v_last_missed, r.day);
      end if;
    end if;
    exit when not v_counting and not v_missed_counting and v_last is not null;
  end loop;

  update public.couples
     set current_streak = v_streak,
         best_streak = greatest(v_best, v_streak),
         last_complete_day = v_last,
         missed_streak = v_missed
   where id = p_couple_id;

  -- GR-036 milestone (once per couple and number)
  if v_streak > 0
     and exists (select 1 from jsonb_array_elements_text(v_rules -> 'streak_milestones') m where m::int = v_streak)
     and not exists (select 1 from public.couple_events e
                     where e.couple_id = p_couple_id and e.type = 'streak_milestone'
                       and e.payload ->> 'days' = v_streak::text) then
    insert into public.couple_events (couple_id, type, day, payload)
    values (p_couple_id, 'streak_milestone', v_last, jsonb_build_object('days', v_streak));
  end if;

  -- GR-050 fall asleep
  if v_missed >= (v_rules ->> 'sleep_after_missed_days')::int then
    update public.creatures set state = 'sleepy', updated_at = public.app_now()
     where couple_id = p_couple_id and state = 'awake'
    returning * into v_creature;
    if v_creature.id is not null then
      v_name := coalesce(v_creature.name, 'Your creature');
      insert into public.couple_events (couple_id, type, day) values (p_couple_id, 'fell_asleep', v_last_missed);
      perform public.enqueue_push_couple(p_couple_id, 'fell_asleep', v_name || ' fell asleep',
        'Check in together to wake them up.', jsonb_build_object('deeplink', 'hatchling://home'),
        'asleep', 'asleep:' || p_couple_id::text || ':' || v_last_missed::text);
    end if;
  end if;
end;
$$;
revoke all on function public.recompute_streak(uuid) from public, anon, authenticated;
grant execute on function public.recompute_streak(uuid) to service_role;

-- ---------------------------------------------------------------------
-- apply_stage_logic (GR-020..022). Never lowers the stage (GR-015).
-- Returns {from, to, hatched, evolved:{from,to}|null}. One event per stage.
-- ---------------------------------------------------------------------
create or replace function public.apply_stage_logic(p_couple_id uuid)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  c_stage_names constant text[] := array['Egg', 'Hatchling', 'Pup', 'Buddy', 'Guardian'];
  v_rules jsonb := public.game_rules();
  v_creature public.creatures;
  v_target int;
  v_from int;
  v_s int;
  v_name text;
begin
  select cr.* into v_creature from public.creatures cr where cr.couple_id = p_couple_id for update;
  if v_creature.id is null then
    return null;
  end if;
  v_from := v_creature.stage;

  select coalesce(max(t.stage), 0) into v_target
  from jsonb_to_recordset(v_rules -> 'stage_thresholds') as t(stage int, xp int)
  where t.xp <= v_creature.xp;
  if not public.couple_has_plus(p_couple_id) then
    v_target := least(v_target, (v_rules ->> 'free_max_stage')::int);
  end if;

  if v_target <= v_from then
    return jsonb_build_object('from', v_from, 'to', v_from, 'hatched', false, 'evolved', null);
  end if;

  update public.creatures
     set stage = v_target, updated_at = public.app_now(),
         hatched_at = coalesce(hatched_at, case when v_from = 0 then public.app_now() end)
   where id = v_creature.id;
  v_name := coalesce(v_creature.name, 'Your creature');

  for v_s in v_from + 1 .. v_target loop
    if v_s = 1 then
      insert into public.couple_events (couple_id, type) values (p_couple_id, 'hatched');
      perform public.enqueue_push_couple(p_couple_id, 'hatched', 'It hatched!', 'Your egg has hatched. Come say hi.',
        jsonb_build_object('deeplink', 'hatchling://evolution/hatched'), 'hatched', 'hatched:' || p_couple_id::text);
    else
      insert into public.couple_events (couple_id, type, payload)
      values (p_couple_id, 'evolved', jsonb_build_object('from', v_s - 1, 'to', v_s));
      perform public.enqueue_push_couple(p_couple_id, 'evolved', v_name || ' grew up',
        v_name || ' just became a ' || c_stage_names[v_s + 1] || '.',
        jsonb_build_object('deeplink', 'hatchling://evolution/' || v_s::text, 'stage', v_s),
        'evolved:' || v_s::text, 'evolved:' || p_couple_id::text || ':' || v_s::text);
    end if;
  end loop;

  return jsonb_build_object('from', v_from, 'to', v_target, 'hatched', v_from = 0,
    'evolved', case when v_target >= 2
                    then jsonb_build_object('from', greatest(v_from, 1), 'to', v_target) end);
end;
$$;
revoke all on function public.apply_stage_logic(uuid) from public, anon, authenticated;
grant execute on function public.apply_stage_logic(uuid) to service_role;


-- ---------------------------------------------------------------------
-- 1.9 submit_checkin (docs/05 §1.9; GR-001..003, 010..015, 031, 062..064, 084)
-- The couple row is locked first, so two partners' check-ins are serialized.
-- ---------------------------------------------------------------------
create or replace function public.submit_checkin(
  p_checkin_id uuid,
  p_goal_id uuid,
  p_verification public.verification_kind,
  p_proof_path text default null,
  p_note text default null,
  p_for_yesterday boolean default false)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := public.app_now();
  v_rules jsonb := public.game_rules();
  v_xp jsonb := v_rules -> 'xp';
  v_couple_id uuid;
  v_couple public.couples;
  v_profile public.profiles;
  v_goal public.goals;
  v_note text;
  v_day date;
  v_existing public.goal_checkins;
  v_cd public.couple_days;
  v_checkin public.goal_checkins;
  v_solo boolean;
  v_own int;
  v_used int;
  v_bonus int := 0;
  v_prior_done boolean;
  v_members int;
  v_done int;
  v_fed boolean := false;
  v_partner uuid;
  v_stage jsonb;
  v_creature public.creatures;
  v_name text;
begin
  if v_uid is null then
    raise exception 'ERR_UNAUTHENTICATED' using errcode = '28000';
  end if;
  if p_checkin_id is null or p_goal_id is null or p_verification is null then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  v_note := nullif(btrim(regexp_replace(coalesce(p_note, ''), '[[:cntrl:]]', '', 'g')), '');
  if char_length(v_note) > 140 then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;

  -- 1. caller, couple (locked)
  v_couple_id := public.member_couple_id(v_uid);
  if v_couple_id is null then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  select c.* into v_couple from public.couples c where c.id = v_couple_id for update;
  if v_couple.status = 'archived' then
    raise exception 'ERR_NOT_IN_COUPLE' using errcode = 'P0001';
  end if;
  select p.* into v_profile from public.profiles p where p.id = v_uid;

  -- 2. idempotency (GR-064): same id -> the stored result, nothing changes
  select k.* into v_existing from public.goal_checkins k where k.id = p_checkin_id;
  if v_existing.id is not null then
    if v_existing.user_id <> v_uid or v_existing.couple_id <> v_couple_id then
      raise exception 'ERR_VALIDATION' using errcode = 'P0001';
    end if;
    return jsonb_build_object(
      'checkin', to_jsonb(v_existing),
      'xp_awarded', v_existing.xp_awarded,
      'bonus_xp', 0,
      'creature', (select to_jsonb(cr) from public.creatures cr where cr.couple_id = v_couple_id),
      'day', (select to_jsonb(d) from public.couple_days d
              where d.couple_id = v_couple_id and d.day = v_existing.local_day),
      'evolved', null, 'hatched', false, 'fed', false, 'replayed', true,
      'streak', jsonb_build_object('current', v_couple.current_streak, 'best', v_couple.best_streak));
  end if;

  -- 3. local day (GR-001/003), goal (GR-062)
  v_day := public.local_day(v_uid);
  if p_for_yesterday then
    v_day := v_day - 1;
    if v_now >= ((v_day + 1)::timestamp + make_interval(hours => (v_rules ->> 'grace_hours')::int))
                at time zone v_profile.timezone then
      raise exception 'ERR_LATE_WINDOW_CLOSED' using errcode = 'P0001';
    end if;
  end if;
  select g.* into v_goal from public.goals g
   where g.id = p_goal_id and g.couple_id = v_couple_id and g.archived_at is null;
  if v_goal.id is null then
    raise exception 'ERR_GOAL_NOT_FOUND' using errcode = 'P0001';
  end if;
  if not (extract(isodow from v_day)::smallint = any (v_goal.days_of_week)) then
    raise exception 'ERR_GOAL_NOT_SCHEDULED' using errcode = 'P0001';
  end if;
  if v_goal.kind = 'personal' and v_goal.owner_id is distinct from v_uid then
    raise exception 'ERR_FORBIDDEN' using errcode = 'P0001';
  end if;

  -- 4. verification equals the goal's; proof path is exactly couple/caller/checkin.jpg (GR-063)
  if p_verification <> v_goal.verification then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;
  if v_goal.verification = 'proof' then
    if p_proof_path is null then
      raise exception 'ERR_PROOF_MISSING' using errcode = 'P0001';
    end if;
    if p_proof_path <> v_couple_id::text || '/' || v_uid::text || '/' || p_checkin_id::text || '.jpg' then
      raise exception 'ERR_VALIDATION' using errcode = 'P0001';
    end if;
    if not exists (select 1 from storage.objects o where o.bucket_id = 'proofs' and o.name = p_proof_path) then
      raise exception 'ERR_PROOF_MISSING' using errcode = 'P0001';
    end if;
  elsif p_proof_path is not null then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;

  -- 5. the couple day row
  insert into public.couple_days (couple_id, day, status, closes_at, rescue_ends_at)
  select v_couple_id, v_day,
         case when v_couple.paused_until is not null and exists (
                select 1 from public.couple_pauses p
                where p.couple_id = v_couple_id and v_day between p.starts_on and p.ends_on)
              then 'paused'::public.day_status else 'open'::public.day_status end,
         w.closes_at, w.rescue_ends_at
  from public.day_window(v_couple_id, v_day) w
  on conflict (couple_id, day) do nothing;
  select d.* into v_cd from public.couple_days d where d.couple_id = v_couple_id and d.day = v_day for update;
  if v_cd.status in ('missed', 'covered') then
    raise exception 'ERR_VALIDATION' using errcode = 'P0001';
  end if;

  -- 6. XP (GR-010..012) and the check-in row
  v_solo := v_couple.status in ('pending', 'solo');
  v_own := case when v_goal.verification = 'proof' then (v_xp ->> 'proof')::int else (v_xp ->> 'honor')::int end;
  if v_solo then
    v_own := greatest(1, floor(v_own * (v_xp ->> 'solo_multiplier')::numeric)::int);
  end if;
  select coalesce(sum(k.xp_awarded), 0) into v_used
  from public.goal_checkins k where k.user_id = v_uid and k.local_day = v_day;
  v_own := greatest(0, least(v_own, (v_xp ->> 'daily_xp_cap_per_user')::int - v_used));

  begin
    insert into public.goal_checkins (id, goal_id, couple_id, user_id, local_day, verification, proof_path, note, xp_awarded, created_at)
    values (p_checkin_id, v_goal.id, v_couple_id, v_uid, v_day, v_goal.verification, p_proof_path, v_note, v_own, v_now)
    returning * into v_checkin;
  exception when unique_violation then
    raise exception 'ERR_ALREADY_CHECKED_IN' using errcode = 'P0001';
  end;

  -- 7. day row
  v_prior_done := v_uid = any (v_cd.done_user_ids);
  update public.couple_days
     set done_user_ids = case when v_prior_done then done_user_ids else array_append(done_user_ids, v_uid) end,
         xp_awarded = xp_awarded + v_own
   where couple_id = v_couple_id and day = v_day
  returning * into v_cd;

  -- 8. shared goal bonus (GR-013): the second member on the same shared goal and day label
  if v_goal.kind = 'shared' and not (v_goal.id = any (v_cd.shared_bonus_goals))
     and exists (select 1 from public.goal_checkins k
                 where k.goal_id = v_goal.id and k.local_day = v_day and k.user_id <> v_uid) then
    v_bonus := (v_xp ->> 'shared_both_bonus')::int;
    update public.couple_days
       set shared_bonus_goals = array_append(shared_bonus_goals, v_goal.id), xp_awarded = xp_awarded + v_bonus
     where couple_id = v_couple_id and day = v_day
    returning * into v_cd;
  end if;

  -- 9. day complete (GR-031) when every present member is done
  select count(*), count(*) filter (where m.user_id = any (v_cd.done_user_ids)) into v_members, v_done
  from public.couple_members m where m.couple_id = v_couple_id and m.left_at is null;
  if v_cd.status in ('open', 'partial_rescuable', 'paused') and v_members > 0 and v_done >= v_members then
    v_fed := true;
    if not v_cd.bonus_awarded then
      v_own := (v_xp ->> 'day_complete_bonus')::int;
      if v_solo then
        v_own := greatest(1, floor(v_own * (v_xp ->> 'solo_multiplier')::numeric)::int);
      end if;
      v_bonus := v_bonus + v_own;
    else
      v_own := 0;
    end if;
    update public.couple_days
       set status = 'complete', bonus_awarded = true, xp_awarded = xp_awarded + v_own
     where couple_id = v_couple_id and day = v_day
    returning * into v_cd;
    insert into public.couple_events (couple_id, type, day) values (v_couple_id, 'day_complete', v_day);
    perform public.recompute_streak(v_couple_id);
    perform public.wake_creature(v_couple_id, v_day);
  end if;

  -- 10. creature XP and stage (GR-020..022)
  update public.creatures
     set xp = xp + v_checkin.xp_awarded + v_bonus, updated_at = v_now
   where couple_id = v_couple_id
  returning * into v_creature;
  v_stage := public.apply_stage_logic(v_couple_id);

  -- 11. pushes (GR-084) and silent refresh for the partner's widget
  select m.user_id into v_partner from public.couple_members m
   where m.couple_id = v_couple_id and m.left_at is null and m.user_id <> v_uid limit 1;
  if v_partner is not null then
    if not v_prior_done and not p_for_yesterday and v_couple.status = 'active'
       and (v_couple.paused_until is null or v_couple.paused_until < v_day)
       and not (v_partner = any (v_cd.done_user_ids)) then
      v_name := coalesce(v_creature.name, 'Your creature');
      perform public.enqueue_push(v_partner, v_couple_id, 'partner_checked_in', v_name,
        v_profile.display_name || ' just checked in. Your turn?',
        jsonb_build_object('deeplink', 'hatchling://home'),
        'partner:' || v_day::text,
        'partner:' || v_partner::text || ':' || public.local_day(v_partner)::text);
    end if;
    perform public.enqueue_push(v_partner, v_couple_id, 'refresh', '', '', '{}'::jsonb, null, null);
  end if;

  -- 12. result
  return jsonb_build_object(
    'checkin', to_jsonb(v_checkin),
    'xp_awarded', v_checkin.xp_awarded,
    'bonus_xp', v_bonus,
    'creature', (select to_jsonb(cr) from public.creatures cr where cr.couple_id = v_couple_id),
    'day', (select to_jsonb(d) from public.couple_days d where d.couple_id = v_couple_id and d.day = v_day),
    'evolved', v_stage -> 'evolved',
    'hatched', coalesce((v_stage ->> 'hatched')::boolean, false),
    'fed', v_fed,
    'replayed', false,
    'streak', (select jsonb_build_object('current', c.current_streak, 'best', c.best_streak)
               from public.couples c where c.id = v_couple_id));
end;
$$;
revoke all on function public.submit_checkin(uuid, uuid, public.verification_kind, text, text, boolean) from public, anon, authenticated;
grant execute on function public.submit_checkin(uuid, uuid, public.verification_kind, text, text, boolean) to authenticated;

-- ---------------------------------------------------------------------
-- accept_invite re-created: same as 0200 plus the partner_joined push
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
  -- GR-080 milestone push to the owner (docs/06 §2.2).
  perform public.enqueue_push(
    v_inv.created_by, v_inv.couple_id, 'partner_joined',
    coalesce((select p.display_name from public.profiles p where p.id = v_uid), 'Your partner') || ' joined',
    'Your egg is on its way to hatching.',
    jsonb_build_object('deeplink', 'hatchling://home'), 'joined', 'joined:' || v_inv.couple_id::text);

  return jsonb_build_object(
    'couple', public.couple_json(v_inv.couple_id),
    'creature', (select to_jsonb(c) from public.creatures c where c.couple_id = v_inv.couple_id));
end;
$$;
revoke all on function public.accept_invite(text) from public, anon, authenticated;
grant execute on function public.accept_invite(text) to authenticated;
