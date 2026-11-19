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

-- ---------------------------------------------------------------------
-- Step 5: push_outbox couple_id, lease column, claim_push_batch  (items 4, 5)
-- ---------------------------------------------------------------------
alter table public.push_outbox
  add column if not exists couple_id uuid references public.couples (id) on delete cascade,
  add column if not exists claimed_until timestamptz;
create index if not exists push_outbox_couple_pending_idx
  on public.push_outbox (couple_id) where sent_at is null;

-- Lease-based claim for the send-push Edge Function (service role only).
-- PostgREST cannot hold row locks across calls, so rows are leased instead.
-- Lease must be longer than the cron interval (60 s).
create or replace function public.claim_push_batch(p_limit int default 100, p_lease_seconds int default 120)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_now timestamptz := public.app_now();
  v_result jsonb;
begin
  if p_limit is null or p_limit < 1 or p_limit > 500 then
    raise exception 'ERR_INVALID_INPUT' using errcode = 'P0001';
  end if;
  if p_lease_seconds is null or p_lease_seconds < 1 then
    raise exception 'ERR_INVALID_INPUT' using errcode = 'P0001';
  end if;

  with picked as (
    select o.id
    from public.push_outbox o
    where o.sent_at is null
      and o.attempts < 5
      and o.send_after <= v_now
      and (o.claimed_until is null or o.claimed_until < v_now)
    order by o.id
    limit p_limit
    for update skip locked
  ), claimed as (
    update public.push_outbox o
       set attempts = o.attempts + 1,
           claimed_until = v_now + make_interval(secs => p_lease_seconds)
      from picked
     where o.id = picked.id
    returning o.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', c.id, 'user_id', c.user_id, 'type', c.type, 'engagement', c.engagement,
           'title', c.title, 'body', c.body, 'payload', c.payload,
           'collapse_id', c.collapse_id, 'local_day', c.local_day, 'attempts', c.attempts,
           'tokens', (select coalesce(jsonb_agg(jsonb_build_object('token', d.token, 'environment', d.environment)), '[]'::jsonb)
                      from public.device_tokens d where d.user_id = c.user_id)
         ) order by c.id), '[]'::jsonb)
    into v_result
  from claimed c;

  return v_result;
end;
$$;
revoke all on function public.claim_push_batch(int, int) from public, anon, authenticated;
grant execute on function public.claim_push_batch(int, int) to service_role;

-- ---------------------------------------------------------------------
-- Step 6: proof photo storage helpers, policies, indexes  (items 2, 3, E2)
-- Path: {couple_id}/{user_id}/{checkin_id}.jpg. Helpers never raise on a
-- malformed path (they return false), so the policies cannot error.
-- No UPDATE policy on purpose: the client uploads with upsert=false and
-- treats 409 as success.
-- ---------------------------------------------------------------------
create or replace function public.can_view_proof(p_name text)
returns boolean
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_couple uuid;
  v_owner  uuid;
begin
  if p_name is null or p_name !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$' then
    return false;
  end if;
  v_couple := split_part(p_name, '/', 1)::uuid;
  v_owner  := split_part(p_name, '/', 2)::uuid;
  if v_owner = auth.uid() then
    return true;
  end if;
  return exists (
    select 1 from public.goal_checkins g
    where g.proof_path = p_name
      and g.couple_id = v_couple
      and public.can_view_since(g.couple_id, g.created_at)
  );
end;
$$;

create or replace function public.can_insert_proof(p_name text)
returns boolean
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_couple uuid;
begin
  if p_name is null or p_name !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$' then
    return false;
  end if;
  if split_part(p_name, '/', 2) <> auth.uid()::text then
    return false;
  end if;
  v_couple := split_part(p_name, '/', 1)::uuid;
  return exists (
    select 1
    from public.couple_members m
    join public.couples c on c.id = m.couple_id
    where m.couple_id = v_couple and m.user_id = auth.uid()
      and m.left_at is null and c.status <> 'archived'
  );
end;
$$;

create or replace function public.can_delete_proof(p_name text)
returns boolean
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
begin
  if p_name is null or p_name !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$' then
    return false;
  end if;
  if split_part(p_name, '/', 2) <> auth.uid()::text then
    return false;
  end if;
  -- a photo attached to a check-in is shared history: it cannot be deleted
  return not exists (select 1 from public.goal_checkins g where g.proof_path = p_name);
end;
$$;

revoke all on function public.can_view_proof(text)   from public, anon, authenticated;
revoke all on function public.can_insert_proof(text) from public, anon, authenticated;
revoke all on function public.can_delete_proof(text) from public, anon, authenticated;
grant execute on function public.can_view_proof(text)   to authenticated;
grant execute on function public.can_insert_proof(text) to authenticated;
grant execute on function public.can_delete_proof(text) to authenticated;

drop policy if exists proofs_insert_own    on storage.objects;
drop policy if exists proofs_select_members on storage.objects;
drop policy if exists proofs_delete_own    on storage.objects;

create policy proofs_insert_own on storage.objects
  for insert to authenticated
  with check (bucket_id = 'proofs' and public.can_insert_proof(name));

create policy proofs_select_members on storage.objects
  for select to authenticated
  using (bucket_id = 'proofs' and public.can_view_proof(name));

create policy proofs_delete_own on storage.objects
  for delete to authenticated
  using (bucket_id = 'proofs' and public.can_delete_proof(name));

create index if not exists goal_checkins_proof_path_idx
  on public.goal_checkins (proof_path) where proof_path is not null;
create index if not exists goal_checkins_couple_created_idx
  on public.goal_checkins (couple_id, created_at);
