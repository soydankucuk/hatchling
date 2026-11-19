# 02 — Database

The authoritative DDL is in `supabase/migrations/20260101000000_init_schema.sql` and `…0100_rls_and_privileges.sql` (already written; **extend with new migrations, do not rewrite history once pushed**). This doc explains intent and invariants.

## 1. Entity overview

```
auth.users 1─1 profiles
profiles 1─n couple_members n─1 couples 1─1 creatures
couples 1─n goals 1─n goal_checkins
couples 1─n couple_days       (one row per couple per date label)
couples 1─n couple_events     (timeline)
couples 1─n nudges, couple_pauses, invites
profiles 1─n device_tokens, push_outbox, user_entitlements(1:1)
storage: bucket "proofs" → {couple_id}/{user_id}/{checkin_id}.jpg
```

## 2. Invariants (enforce with constraints/tests)
1. A user has **at most one** membership with `left_at is null` (partial unique index).
2. A couple has exactly one creature (unique `creatures.couple_id`).
3. `goals.kind='shared'` ⇒ `owner_id is null`; `'personal'` ⇒ `owner_id is not null`.
4. `goal_checkins`: unique `(goal_id, user_id, local_day)`; `verification='proof'` ⇔ `proof_path is not null`.
5. `couple_days.done_user_ids` is a set (no duplicates) of members; `status='complete'` ⇒ all present members are in it.
6. XP and stage are monotonic non-decreasing.
7. `couples.status` transitions: `pending → active` (accept_invite) · `active → solo` (partner deletes account) · any non-archived → `archived` (archive_couple). `archived` is terminal. `solo`/`pending` never become `active` again (new partner ⇒ new couple + new egg; protects the old partner's memories).
8. Present members of a couple = `couple_members` rows (the user rows disappear on account deletion via cascade). `left_at` is set on archive for both members.
9. No client-side direct writes to game tables (grants revoked). All mutations go through functions in 05.

## 3. Index and performance notes
- Hot reads: `get_home_state` touches one couple, ≤ 6 goals, ≤ 12 check-ins for one day → indexed by `(couple_id, local_day)`.
- Memory timeline pagination uses `couple_events (couple_id, created_at desc)` and `goal_checkins (couple_id, created_at desc)` — **add** an index on `goal_checkins (couple_id, created_at)` and `goal_checkins (proof_path) where proof_path is not null` (done in 0150).
- Cron scan: `couple_days_open_idx` on `closes_at` for status open/partial.
- Expected scale (year 1): ≤ 50k couples, ≤ 2M check-ins. No partitioning needed.

## 3b. Additional migrations you must create (in this order)
0. `…0150_m1_spec_fixes.sql` (written): `app_now()`, `game_rules()`, `local_day(uid)`, `day_window(couple, day)`, function privileges/search_path, SET NULL FKs + `prepare_account_deletion`, `app_now()` defaults, config-driven cover tokens and invite TTL, `push_outbox.couple_id/claimed_until` + `claim_push_batch`, storage helpers/policies and indexes.
1. `…0200_functions_core.sql` — helpers + RPCs from 05 §1 (create_couple … get_memory) + `recompute_streak`, `apply_stage_logic`, `enqueue_push`, `user_has_plus`, `couple_has_plus`.
2. `…0300_cron.sql` — `process_day_closures`, `enqueue_morning_reminders`, `refresh_cover_tokens`, and `cron.schedule(...)` entries (05 §3).
3. `…0400_analytics_views.sql` — views in 07 §3 (schema `analytics`, no grants to `authenticated`).
4. `…0500_seed_links.sql` — `insert into app_config(key,value) values ('links', '{"invite_base":"https://INVITE_DOMAIN/i/","privacy":"…","terms":"…","support_email":"…"}')` with placeholders the human edits.
All function bodies: `language plpgsql`, `security definer`, `set search_path = public, pg_temp`, no dynamic SQL, per function: `revoke all … from public, anon, authenticated;` then `grant execute … to authenticated` for RPCs; internal functions get no grant to `authenticated` (`to service_role` only when the Edge Functions need them). Time-dependent code uses `app_now()`, never `now()`. Cover tokens and invite TTL come from `game_rules()`.

## 4. Data lifecycle
- **Delete account:** see 05 §4.3. Cascades remove profile, memberships, own check-ins, own device tokens, own entitlement row; storage objects deleted explicitly. `couples.created_by`, `invites.created_by/accepted_by`, `couple_pauses.created_by`, `couple_days.covered_by` are `ON DELETE SET NULL`; `prepare_account_deletion(uid)` runs first (couple -> solo/archived, invites expired, unsent pushes removed).
- **Archive:** data retained; both members read-only access. Photos retained until either member deletes their account (their photos are then removed).
- **Retention jobs:** see 05 §3 `purge_old_data`.
- **Backups:** managed by Supabase; mention in privacy policy that deleted data may persist in backups ≤ 30 days.

## 5. Seed data for local dev (`supabase/seed.sql`)
Create two auth users via SQL (`insert into auth.users …` is awkward; prefer using the Supabase Admin API from a Deno script `supabase/seed/seed.ts` run manually) and fixtures: one active couple (Istanbul + New York), 3 goals, 10 days of history mixing complete/partial/missed, one sleepy creature scenario. Used by UI debugging and by pgTAP fixtures helper `tests/helpers.sql` (functions `tests.make_user(tz)`, `tests.make_couple(a,b)`, `tests.at(timestamptz)` to override `now()` — implement by having game functions call `public.app_now()` which returns `coalesce(nullif(current_setting('app.now_override', true), '')::timestamptz, now())`; **all time-dependent logic MUST use `app_now()`** so tests can travel in time).
