-- =====================================================================
-- Hatchling: row level security, privileges, realtime publication
-- Principle: clients READ via RLS; clients WRITE game state only through
-- SECURITY DEFINER functions (docs/05-backend-api.md). Direct DML is revoked.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Helper functions (SECURITY DEFINER so they bypass RLS and avoid recursion)
-- ---------------------------------------------------------------------
create or replace function public.is_couple_member(cid uuid)
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.couple_members m
    where m.couple_id = cid and m.user_id = auth.uid()
  );
$$;

-- True when the caller is a member of the couple AND ts is not older than the
-- caller's join time. Hides pre-join history (owner's earlier photos/events)
-- from a partner who joins later. The owner's joined_at equals couple creation,
-- so the owner sees everything.
create or replace function public.can_view_since(cid uuid, ts timestamptz)
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.couple_members m
    where m.couple_id = cid and m.user_id = auth.uid() and ts >= m.joined_at
  );
$$;

create or replace function public.shares_couple_with(uid uuid)
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (
    select 1
    from public.couple_members a
    join public.couple_members b on b.couple_id = a.couple_id
    where a.user_id = auth.uid() and b.user_id = uid
  );
$$;

-- ---------------------------------------------------------------------
-- Default: nobody can execute functions unless explicitly granted.
-- ---------------------------------------------------------------------
alter default privileges in schema public revoke execute on functions from public, anon;

revoke all on all tables    in schema public from anon;
revoke all on all sequences in schema public from anon;
revoke insert, update, delete, truncate on all tables in schema public from authenticated;

grant usage on schema public to authenticated;
grant select on
  public.profiles, public.couples, public.couple_members, public.invites,
  public.creatures, public.goals, public.goal_checkins, public.couple_days,
  public.couple_events, public.nudges, public.device_tokens, public.user_entitlements,
  public.couple_pauses, public.app_config
to authenticated;

-- Direct writes allowed from the client (everything else goes through RPC):
grant update (display_name, avatar_color, locale, notif_morning_enabled,
              notif_morning_local_time, notif_partner_enabled, onboarding_completed_at)
  on public.profiles to authenticated;
grant insert, update, delete on public.device_tokens to authenticated;
grant insert on public.reports to authenticated;

-- ---------------------------------------------------------------------
-- Enable RLS everywhere
-- ---------------------------------------------------------------------
alter table public.profiles          enable row level security;
alter table public.couples           enable row level security;
alter table public.couple_members    enable row level security;
alter table public.invites           enable row level security;
alter table public.invite_attempts   enable row level security;
alter table public.creatures         enable row level security;
alter table public.goals             enable row level security;
alter table public.goal_checkins     enable row level security;
alter table public.couple_days       enable row level security;
alter table public.couple_events     enable row level security;
alter table public.nudges            enable row level security;
alter table public.device_tokens     enable row level security;
alter table public.push_outbox       enable row level security;
alter table public.user_entitlements enable row level security;
alter table public.couple_pauses     enable row level security;
alter table public.reports           enable row level security;
alter table public.app_config        enable row level security;
-- invite_attempts, push_outbox: RLS on, NO policies => service role / definer functions only.

-- ---------------------------------------------------------------------
-- Policies
-- ---------------------------------------------------------------------
create policy profiles_select on public.profiles
  for select to authenticated
  using (id = auth.uid() or public.shares_couple_with(id));

create policy profiles_update_self on public.profiles
  for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

create policy couples_select on public.couples
  for select to authenticated using (public.is_couple_member(id));

create policy couple_members_select on public.couple_members
  for select to authenticated using (public.is_couple_member(couple_id));

create policy invites_select_creator on public.invites
  for select to authenticated using (created_by = auth.uid());

create policy creatures_select on public.creatures
  for select to authenticated using (public.is_couple_member(couple_id));

create policy goals_select on public.goals
  for select to authenticated using (public.is_couple_member(couple_id));

create policy goal_checkins_select on public.goal_checkins
  for select to authenticated
  using (user_id = auth.uid() or public.can_view_since(couple_id, created_at));

create policy couple_days_select on public.couple_days
  for select to authenticated using (public.is_couple_member(couple_id));

create policy couple_events_select on public.couple_events
  for select to authenticated using (public.can_view_since(couple_id, created_at));

create policy nudges_select on public.nudges
  for select to authenticated using (from_user = auth.uid() or to_user = auth.uid());

create policy device_tokens_all_own on public.device_tokens
  for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy user_entitlements_select_own on public.user_entitlements
  for select to authenticated using (user_id = auth.uid());

create policy couple_pauses_select on public.couple_pauses
  for select to authenticated using (public.is_couple_member(couple_id));

create policy reports_insert_own on public.reports
  for insert to authenticated
  with check (reporter_id = auth.uid() and public.is_couple_member(couple_id));

create policy app_config_select on public.app_config
  for select to authenticated using (true);

-- ---------------------------------------------------------------------
-- Storage policies for the private "proofs" bucket
-- Object path convention: {couple_id}/{user_id}/{checkin_id}.jpg
-- ---------------------------------------------------------------------
create policy proofs_insert_own on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'proofs'
    and (storage.foldername(name))[2] = auth.uid()::text
    and public.is_couple_member(((storage.foldername(name))[1])::uuid)
  );

create policy proofs_select_members on storage.objects
  for select to authenticated
  using (
    bucket_id = 'proofs'
    and public.is_couple_member(((storage.foldername(name))[1])::uuid)
  );

create policy proofs_delete_own on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'proofs'
    and (storage.foldername(name))[2] = auth.uid()::text
  );

-- ---------------------------------------------------------------------
-- Realtime: stream partner activity to the client while the app is foregrounded.
-- ---------------------------------------------------------------------
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table
      public.couples, public.creatures, public.goal_checkins,
      public.couple_days, public.nudges, public.couple_events, public.goals;
  end if;
end
$$;
