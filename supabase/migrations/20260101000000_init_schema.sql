-- =====================================================================
-- Hatchling: initial schema
-- Source of truth: docs/02-database.md. Keep this file and that doc in sync.
-- All game state is written ONLY by SECURITY DEFINER functions (see docs/05).
-- =====================================================================

create extension if not exists pgcrypto;
create extension if not exists pg_net;
create extension if not exists pg_cron;

-- ---------------------------------------------------------------------
-- Enums
-- ---------------------------------------------------------------------
create type public.couple_status    as enum ('pending', 'active', 'solo', 'archived');
create type public.goal_kind        as enum ('personal', 'shared');
create type public.verification_kind as enum ('honor', 'proof');
create type public.day_status       as enum ('open', 'complete', 'partial_rescuable', 'covered', 'missed', 'paused');
create type public.creature_state   as enum ('awake', 'sleepy');
create type public.event_type       as enum (
  'partner_joined', 'hatched', 'evolved', 'day_complete', 'streak_milestone',
  'fell_asleep', 'woke_up', 'covered', 'paused', 'resumed', 'retired'
);

-- ---------------------------------------------------------------------
-- profiles (1:1 with auth.users)
-- ---------------------------------------------------------------------
create table public.profiles (
  id                       uuid primary key references auth.users (id) on delete cascade,
  display_name             text not null default 'Me' check (char_length(display_name) between 1 and 30),
  timezone                 text not null default 'UTC',
  timezone_changed_at      timestamptz,
  locale                   text not null default 'en',
  avatar_color             smallint not null default 0 check (avatar_color between 0 and 7),
  onboarding_completed_at  timestamptz,
  notif_morning_enabled    boolean not null default true,
  notif_morning_local_time time not null default '09:00',
  notif_partner_enabled    boolean not null default true,
  created_at               timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- couples + members
-- ---------------------------------------------------------------------
create table public.couples (
  id                 uuid primary key default gen_random_uuid(),
  status             public.couple_status not null default 'pending',
  created_by         uuid not null references public.profiles (id),
  created_at         timestamptz not null default now(),
  activated_at       timestamptz,
  archived_at        timestamptz,
  paused_until       date,
  current_streak     int not null default 0 check (current_streak >= 0),
  best_streak        int not null default 0 check (best_streak >= 0),
  last_complete_day  date,
  last_processed_day date,
  missed_streak      int not null default 0 check (missed_streak >= 0)
);

create table public.couple_members (
  couple_id             uuid not null references public.couples (id) on delete cascade,
  user_id               uuid not null references public.profiles (id) on delete cascade,
  role                  text not null check (role in ('owner', 'partner')),
  joined_at             timestamptz not null default now(),
  left_at               timestamptz,
  cover_tokens          int not null default 2 check (cover_tokens between 0 and 2),
  cover_tokens_reset_on date not null default (date_trunc('month', now())::date),
  primary key (couple_id, user_id)
);

-- A user may be in at most ONE non-archived couple at a time.
create unique index one_active_couple_per_user
  on public.couple_members (user_id) where left_at is null;
create index couple_members_user_idx on public.couple_members (user_id);

-- ---------------------------------------------------------------------
-- invites
-- ---------------------------------------------------------------------
create table public.invites (
  id          uuid primary key default gen_random_uuid(),
  couple_id   uuid not null references public.couples (id) on delete cascade,
  code        text not null unique check (code ~ '^[A-HJ-KM-NP-Z2-9]{8}$'),
  created_by  uuid not null references public.profiles (id),
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null default (now() + interval '7 days'),
  accepted_by uuid references public.profiles (id),
  accepted_at timestamptz
);
create index invites_couple_idx on public.invites (couple_id);

create table public.invite_attempts (
  id           bigserial primary key,
  user_id      uuid not null references public.profiles (id) on delete cascade,
  attempted_at timestamptz not null default now(),
  success      boolean not null default false
);
create index invite_attempts_user_time_idx on public.invite_attempts (user_id, attempted_at desc);

-- ---------------------------------------------------------------------
-- creature (exactly one per couple)
-- ---------------------------------------------------------------------
create table public.creatures (
  id          uuid primary key default gen_random_uuid(),
  couple_id   uuid not null unique references public.couples (id) on delete cascade,
  species     text not null default 'blobby',
  name        text check (name is null or char_length(name) between 1 and 20),
  stage       smallint not null default 0 check (stage between 0 and 4),
  xp          int not null default 0 check (xp >= 0),
  state       public.creature_state not null default 'awake',
  hatched_at  timestamptz,
  updated_at  timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- goals
-- ---------------------------------------------------------------------
create table public.goals (
  id           uuid primary key default gen_random_uuid(),
  couple_id    uuid not null references public.couples (id) on delete cascade,
  kind         public.goal_kind not null,
  owner_id     uuid references public.profiles (id) on delete cascade,
  title        text not null check (char_length(title) between 1 and 60),
  emoji        text not null default '⭐' check (char_length(emoji) between 1 and 8),
  template_key text,
  verification public.verification_kind not null default 'honor',
  days_of_week smallint[] not null default '{1,2,3,4,5,6,7}'
               check (days_of_week <@ array[1,2,3,4,5,6,7]::smallint[] and cardinality(days_of_week) >= 1),
  position     int not null default 0,
  created_at   timestamptz not null default now(),
  archived_at  timestamptz,
  check ((kind = 'personal' and owner_id is not null) or (kind = 'shared' and owner_id is null))
);
create index goals_couple_active_idx on public.goals (couple_id) where archived_at is null;

-- ---------------------------------------------------------------------
-- check-ins (id is CLIENT-GENERATED for idempotent retries)
-- ---------------------------------------------------------------------
create table public.goal_checkins (
  id           uuid primary key,
  goal_id      uuid not null references public.goals (id) on delete cascade,
  couple_id    uuid not null references public.couples (id) on delete cascade,
  user_id      uuid not null references public.profiles (id) on delete cascade,
  local_day    date not null,
  verification public.verification_kind not null,
  proof_path   text,
  note         text check (note is null or char_length(note) <= 140),
  xp_awarded   int not null default 0 check (xp_awarded >= 0),
  created_at   timestamptz not null default now(),
  unique (goal_id, user_id, local_day),
  check ((verification = 'proof') = (proof_path is not null))
);
create index goal_checkins_couple_day_idx on public.goal_checkins (couple_id, local_day);
create index goal_checkins_user_day_idx   on public.goal_checkins (user_id, local_day);

-- ---------------------------------------------------------------------
-- couple_days: one row per couple per calendar day label
-- ---------------------------------------------------------------------
create table public.couple_days (
  couple_id           uuid not null references public.couples (id) on delete cascade,
  day                 date not null,
  status              public.day_status not null default 'open',
  done_user_ids       uuid[] not null default '{}',
  xp_awarded          int not null default 0,
  bonus_awarded       boolean not null default false,
  shared_bonus_goals  uuid[] not null default '{}',
  covered_by          uuid references public.profiles (id),
  closes_at           timestamptz not null,
  rescue_ends_at      timestamptz not null,
  created_at          timestamptz not null default now(),
  primary key (couple_id, day)
);
create index couple_days_open_idx on public.couple_days (closes_at) where status in ('open', 'partial_rescuable');

-- ---------------------------------------------------------------------
-- events feed (Memory timeline) + nudges
-- ---------------------------------------------------------------------
create table public.couple_events (
  id         uuid primary key default gen_random_uuid(),
  couple_id  uuid not null references public.couples (id) on delete cascade,
  type       public.event_type not null,
  day        date,
  payload    jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index couple_events_couple_time_idx on public.couple_events (couple_id, created_at desc);

create table public.nudges (
  id          uuid primary key default gen_random_uuid(),
  couple_id   uuid not null references public.couples (id) on delete cascade,
  from_user   uuid not null references public.profiles (id) on delete cascade,
  to_user     uuid not null references public.profiles (id) on delete cascade,
  goal_id     uuid not null references public.goals (id) on delete cascade,
  sticker_key text not null check (sticker_key in ('cheer', 'hug', 'you_got_this', 'miss_you', 'proud')),
  local_day   date not null,
  created_at  timestamptz not null default now(),
  read_at     timestamptz,
  unique (from_user, goal_id, local_day)
);
create index nudges_to_user_idx on public.nudges (to_user, created_at desc);

-- ---------------------------------------------------------------------
-- push infrastructure
-- ---------------------------------------------------------------------
create table public.device_tokens (
  token        text primary key,
  user_id      uuid not null references public.profiles (id) on delete cascade,
  platform     text not null default 'ios' check (platform = 'ios'),
  environment  text not null check (environment in ('sandbox', 'production')),
  created_at   timestamptz not null default now(),
  last_seen_at timestamptz not null default now()
);
create index device_tokens_user_idx on public.device_tokens (user_id);

create table public.push_outbox (
  id          bigserial primary key,
  user_id     uuid not null references public.profiles (id) on delete cascade,
  type        text not null check (type in (
                'nudge', 'partner_checked_in', 'morning_reminder',
                'hatched', 'evolved', 'rescue_available', 'partner_joined', 'fell_asleep',
                'refresh')),
  -- engagement = counts toward the daily cap (nudge, partner_checked_in, morning_reminder).
  -- milestone and silent 'refresh' pushes are engagement = false.
  engagement  boolean not null,
  title       text not null,
  body        text not null,
  payload     jsonb not null default '{}'::jsonb,
  collapse_id text,
  dedupe_key  text,
  local_day   date,
  send_after  timestamptz not null default now(),
  sent_at     timestamptz,
  attempts    int not null default 0,
  last_error  text,
  created_at  timestamptz not null default now()
);
create unique index push_outbox_dedupe_idx on public.push_outbox (dedupe_key) where dedupe_key is not null;
create index push_outbox_pending_idx on public.push_outbox (send_after) where sent_at is null and attempts < 5;

-- ---------------------------------------------------------------------
-- entitlements (mirrored from RevenueCat webhook; keyed by USER)
-- ---------------------------------------------------------------------
create table public.user_entitlements (
  user_id     uuid primary key references public.profiles (id) on delete cascade,
  plus        boolean not null default false,
  product_id  text,
  expires_at  timestamptz,
  will_renew  boolean,
  environment text check (environment in ('SANDBOX', 'PRODUCTION')),
  updated_at  timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- misc: pauses, reports, remote config
-- ---------------------------------------------------------------------
create table public.couple_pauses (
  id         uuid primary key default gen_random_uuid(),
  couple_id  uuid not null references public.couples (id) on delete cascade,
  starts_on  date not null,
  ends_on    date not null check (ends_on >= starts_on),
  created_by uuid not null references public.profiles (id),
  created_at timestamptz not null default now()
);
create index couple_pauses_couple_idx on public.couple_pauses (couple_id, starts_on desc);

create table public.reports (
  id          uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles (id) on delete cascade,
  couple_id   uuid not null references public.couples (id) on delete cascade,
  checkin_id  uuid references public.goal_checkins (id) on delete set null,
  reason      text not null check (reason in ('inappropriate_photo', 'harassment', 'other')),
  details     text check (details is null or char_length(details) <= 500),
  created_at  timestamptz not null default now()
);

create table public.app_config (
  key        text primary key,
  value      jsonb not null,
  updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- new auth user -> profile row
-- ---------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id) values (new.id) on conflict (id) do nothing;
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------
-- Storage bucket for proof photos (private)
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('proofs', 'proofs', false, 1048576, array['image/jpeg'])
on conflict (id) do nothing;

-- ---------------------------------------------------------------------
-- Remote game config (tunable without an app release). See docs/03-game-rules.md.
-- ---------------------------------------------------------------------
insert into public.app_config (key, value) values (
  'game_rules',
  '{
    "xp": {
      "honor": 2,
      "proof": 4,
      "shared_both_bonus": 6,
      "day_complete_bonus": 10,
      "solo_multiplier": 0.5,
      "daily_xp_cap_per_user": 24
    },
    "stage_thresholds": [
      {"stage": 1, "xp": 50},
      {"stage": 2, "xp": 200},
      {"stage": 3, "xp": 700},
      {"stage": 4, "xp": 1800}
    ],
    "free_max_stage": 3,
    "grace_hours": 3,
    "rescue_hours": 24,
    "sleep_after_missed_days": 2,
    "cover_tokens_per_month": 2,
    "goal_limits": {
      "free": {"personal": 1, "shared": 1},
      "plus": {"personal": 3, "shared": 3}
    },
    "pause": {"max_days": 14, "max_per_90_days": 3},
    "streak_milestones": [3, 7, 14, 30, 50, 100, 150, 200, 365],
    "push": {"max_engagement_per_local_day": 2, "quiet_start": "22:00", "quiet_end": "07:00"},
    "invite": {"ttl_days": 7, "max_failed_attempts_per_hour": 5},
    "timezone_change_cooldown_hours": 6
  }'::jsonb
)
on conflict (key) do nothing;

-- Placeholders: the human edits these (docs/10-human-tasks.md H11/H12).
insert into public.app_config (key, value) values
  ('links', '{
    "invite_base": "https://example.com/i/",
    "privacy": "https://example.com/privacy",
    "terms": "https://example.com/terms",
    "support_email": "support@example.com"
  }'::jsonb),
  ('flags', '{
    "paywall_after_evolution": true,
    "share_card": true
  }'::jsonb)
on conflict (key) do nothing;
