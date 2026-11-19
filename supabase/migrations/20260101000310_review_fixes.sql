-- 0310: code review fixes (altan). Functions are re-created; older migrations stay untouched.
--  1. submit_checkin: a closed day (partial_rescuable, or past closes_at) cannot be completed by a normal
--     check-in, e.g. after moving the timezone west (update_timezone does not recompute day rows).
--  2. accept_invite: lock order couple -> invite (same as regenerate_invite / archive_couple), no deadlock.
--  3. reorder_goals: personal goals of the partner are ignored.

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
  -- A closed day takes no normal check-in. update_timezone does not recompute day rows, so a member who
  -- moves west could otherwise land on a day that is already rescuable/closed (GR-003, GR-032).
  if v_cd.status = 'partial_rescuable'
     or (v_cd.status = 'open' and v_now >= v_cd.closes_at) then
    raise exception 'ERR_LATE_WINDOW_CLOSED' using errcode = 'P0001';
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
  v_couple_id uuid;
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
  -- Lock order couple -> invite (regenerate_invite / archive_couple use the same), so no deadlock:
  -- find the couple without a lock, lock it, then re-read the invite FOR UPDATE and re-check.
  select i.couple_id into v_couple_id
  from public.invites i join public.couples c on c.id = i.couple_id
  where i.code = v_code and c.status = 'pending'
    and i.accepted_at is null and i.expires_at > v_now;
  if v_couple_id is not null then
    perform 1 from public.couples c where c.id = v_couple_id for update;
    select i.* into v_inv
    from public.invites i join public.couples c on c.id = i.couple_id
    where i.code = v_code and i.couple_id = v_couple_id and c.status = 'pending'
      and i.accepted_at is null and i.expires_at > v_now
    for update of i;
  end if;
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

-- ---------------------------------------------------------------------
-- reorder_goals: shared goals of the couple and the caller's own personal goals only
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
   where g.id = o.id and g.couple_id = v_couple_id and g.archived_at is null
     and (g.kind = 'shared' or g.owner_id = v_uid);
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function public.reorder_goals(uuid[]) from public, anon, authenticated;
grant execute on function public.reorder_goals(uuid[]) to authenticated;
