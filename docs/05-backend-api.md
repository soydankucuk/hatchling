# 05 — Backend API (Postgres functions, Edge Functions, cron)

Backend = Supabase (Postgres 15+, Auth, Storage, Realtime, Edge Functions on Deno/TypeScript, `pg_cron`, `pg_net`). The iOS client talks to it through `supabase-swift`:
- **Reads:** PostgREST selects (RLS enforced) + the aggregate RPC `get_home_state`.
- **Writes:** RPCs below only. Direct DML is revoked (see RLS migration).

All RPCs are `SECURITY DEFINER`, `set search_path = public, pg_temp`, and begin with `v_uid := auth.uid(); if v_uid is null then raise exception 'ERR_UNAUTHENTICATED' using errcode='28000'; end if;`. Privileges: `revoke all on function … from public, anon, authenticated; grant execute on function … to authenticated;` (default privileges close new functions, but be explicit; internal functions get no `authenticated` grant).

## 0. Error contract

Raise with `raise exception '<CODE>' using errcode = 'P0001'`. The client maps `message` to a typed `AppError` and localized copy (`11-copy-and-design.md` §Errors).

| Code | Meaning |
|---|---|
| ERR_UNAUTHENTICATED | no session |
| ERR_VALIDATION | bad argument (length, range, enum) |
| ERR_NOT_IN_COUPLE | caller has no non-archived couple |
| ERR_ALREADY_IN_COUPLE | caller already in a non-archived couple |
| ERR_INVITE_INVALID | code unknown, expired, or already used |
| ERR_INVITE_OWN | caller tried to accept own invite |
| ERR_INVITE_RATE_LIMITED | too many failed attempts in the last hour |
| ERR_COUPLE_NOT_ACTIVE | operation needs status `active` |
| ERR_GOAL_LIMIT | free/plus limit hit (GR-061) |
| ERR_GOAL_NOT_FOUND / ERR_GOAL_NOT_SCHEDULED | |
| ERR_ALREADY_CHECKED_IN | different checkin id for same goal/day |
| ERR_PROOF_MISSING | proof goal but no uploaded object |
| ERR_LATE_WINDOW_CLOSED | GR-003 |
| ERR_NUDGE_LIMIT | one per goal per day |
| ERR_NO_COVER_TOKENS / ERR_NOT_RESCUABLE / ERR_CANNOT_COVER_SELF | GR-032 |
| ERR_PAUSE_LIMIT / ERR_ALREADY_PAUSED / ERR_NOT_PAUSED | GR-055 |
| ERR_TZ_INVALID / ERR_TZ_COOLDOWN | GR-005 |
| ERR_FORBIDDEN | caller not allowed (e.g. editing a partner's personal goal) |

## 1. RPC reference

Types: `uuid`, `date`, `text`, `jsonb`. All return `jsonb` unless noted. JSON keys are `snake_case`; the Swift client decodes with `.convertFromSnakeCase`.

### 1.1 `create_couple()` → `{couple, invite, creature}`
- Fails `ERR_ALREADY_IN_COUPLE` if caller has an open membership (`left_at is null`).
- Inserts `couples(status='pending', created_by=caller)`, `couple_members(role='owner')`, `creatures(stage=0)`, and an `invites` row with a random 8-char code from alphabet `ABCDEFGHJKMNPQRSTUVWXYZ23456789` (retry on unique violation, ≤5 times).
- Returns `invite.code`, `invite.expires_at`, `invite.url = 'https://{INVITE_DOMAIN}/i/' || code` (domain from env `INVITE_DOMAIN` stored in `app_config.key='links'`).

### 1.2 `regenerate_invite()` → `{invite}`
- Owner of a `pending` couple only. Expires the old unused invite (`expires_at = now()`), creates a new one.

### 1.3 `accept_invite(p_code text)` → `{couple, creature}`
1. Rate limit: count `invite_attempts` for caller in last hour where `success=false`; if ≥ `invite.max_failed_attempts_per_hour` → `ERR_INVITE_RATE_LIMITED`.
2. Normalize code: `upper(trim(p_code))`, strip spaces/hyphens.
3. Lock invite row `FOR UPDATE`; reject (and log failed attempt) if missing / `accepted_at is not null` / `expires_at < now()` → `ERR_INVITE_INVALID`. If `created_by = caller` → `ERR_INVITE_OWN`.
4. If caller already in an open couple → `ERR_ALREADY_IN_COUPLE`.
5. Insert member `(role='partner')`, set invite accepted, `couples.status='active'`, `activated_at=now()`; log success attempt.
6. Events: `partner_joined`. Push `partner_joined` to the owner.
7. Create today's `couple_days` row if missing.

**Failure convention (DECISIONS 2026-11-19):** for an unknown, expired or used code, `accept_invite` and `peek_invite` do NOT raise; they return `{"error":"ERR_INVITE_INVALID"}` so the failed attempt stays recorded in `invite_attempts` (a raise would roll it back). All other errors in this section still raise.

### 1.3b `peek_invite(p_code text)` → `{inviter_name, expires_at}`
Read-only preview used by the join screen and invite deep links. Same normalization and rate limiting as `accept_invite` (failed lookups are logged to `invite_attempts`), returns `ERR_INVITE_INVALID` for unknown/expired/used codes and `ERR_INVITE_OWN` for the caller's own invite. Never returns the couple id.

### 1.4 `get_home_state()` → jsonb (see §2 for exact shape)
Single round trip for the Home screen and the widget snapshot. Read-only, `STABLE`. Returns `null` couple if caller has none.

### 1.5 `create_goal(p_kind goal_kind, p_title text, p_emoji text, p_verification verification_kind, p_days_of_week smallint[], p_template_key text)` → `{goal}`
- Validates lengths; trims title; reject titles that are empty after trim.
- `personal` → `owner_id = caller`; `shared` → `owner_id = null`.
- Enforces GR-061 limit (counts per member for personal; per couple for shared).
- Requires status in (`pending`,`active`,`solo`). `position = max(position)+1`.

### 1.6 `update_goal(p_goal_id uuid, p_title text, p_emoji text, p_days_of_week smallint[], p_verification verification_kind)` → `{goal}`
- Personal goals: only owner. Shared goals: either member. `verification` change allowed only if the goal has zero check-ins (else `ERR_VALIDATION`).

### 1.7 `archive_goal(p_goal_id uuid)` → `{ok:true}` (same permissions); sets `archived_at`. Check-in history is kept.

### 1.8 `reorder_goals(p_ids uuid[])` → `{ok:true}` — updates `position` for goals in caller's couple (ignore ids not in couple).

### 1.9 `submit_checkin(p_checkin_id uuid, p_goal_id uuid, p_verification verification_kind, p_proof_path text, p_note text, p_for_yesterday boolean default false)` → `{checkin, xp_awarded, creature, day, evolved, hatched, streak, fed}`
Algorithm (single transaction, `SELECT … FOR UPDATE` on the couple row to serialize concurrent partner check-ins):
1. Load caller profile + open membership + couple (must be status ≠ archived).
2. Idempotency: if a check-in with `id = p_checkin_id` exists and `user_id = caller` → return the stored result (rebuild from rows) without mutation.
3. Compute `local_day` (GR-001/GR-003). Load goal; must belong to couple, not archived, scheduled for `local_day`'s ISO weekday (GR-062). Personal goals: `owner_id = caller` else `ERR_FORBIDDEN`.
4. `verification` must equal the goal's verification (client cannot downgrade); proof requires `p_proof_path = couple_id/caller/p_checkin_id.jpg` and an existing `storage.objects` row (`ERR_PROOF_MISSING`).
5. Upsert `couple_days` row for `local_day` (compute `closes_at` per GR-004). If the row status is `missed` or `covered` → `ERR_VALIDATION` (too late). If `open`/`partial_rescuable` proceed.
6. Compute XP per GR-010..012. Insert `goal_checkins`. On unique violation (different id): `ERR_ALREADY_CHECKED_IN`.
7. Update `couple_days.done_user_ids` (array_append if absent), `xp_awarded += xp`.
8. Shared bonus GR-013: if goal is shared and the partner already has a check-in on that goal for the same `local_day` and goal id ∉ `shared_bonus_goals`: add bonus xp, append id.
9. If all present members done → GR-031 (status `complete`, bonus GR-014, event `day_complete`, `recompute_streak`, wake).
   If status was `partial_rescuable` and the late member completes within the window, the day becomes `complete` (no cover needed).
10. Add XP to `creatures.xp`; run stage logic GR-020..022 (events + pushes).
11. Push `partner_checked_in` per GR-084.
12. Return JSON: `xp_awarded`, `evolved:{from,to}|null`, `hatched:boolean`, `fed:boolean` (= day became complete now), the refreshed creature and day row, and `streak:{current,best}`.

### 1.10 `send_nudge(p_goal_id uuid, p_sticker_key text)` → `{nudge, push_delivered}` — GR-070.
### 1.11 `mark_nudges_read()` → `{ok:true}` — sets `read_at` for the caller's unread received nudges.
### 1.12 `use_cover_token(p_day date)` → `{day, tokens_left}` — GR-032.
### 1.13 `rename_creature(p_name text)` → `{creature}` — either member; trims; 1–20 chars; strip control chars.
### 1.14 `pause_couple(p_days int)` / `resume_couple()` → `{couple}` — GR-055. Requires `active` or `solo`/`pending`.
### 1.15 `archive_couple()` → `{ok:true}` — sets status `archived`, `archived_at`, `left_at = app_now()` on both members, event `retired`, and `delete from push_outbox where couple_id = X and sent_at is null` (`enqueue_push` takes `p_couple_id`). Both members keep read access to history. Either member can call it.
### 1.16 `update_timezone(p_tz text)` → `{timezone}` — GR-005.
### 1.17 `get_memory(p_cursor timestamptz default null, p_limit int default 30)` → `{items, next_cursor}`
Union of `couple_events` and proof check-ins (RLS-aware via `can_view_since`), newest first. Item shape: `{kind:'event'|'proof', id, created_at, day, event_type?, payload?, checkin?:{goal_title, emoji, user_id, proof_path, note}}`. Cursor pagination on `created_at`.
Also supports archived couples via `get_memory_for_couple(p_couple_id uuid, …)` (member check).
### 1.18 `list_past_couples()` → `[{couple_id, archived_at, creature:{name, stage}, best_streak}]`.
### 1.19 `register_device(p_token text, p_environment text)` is NOT an RPC: the client upserts `device_tokens` directly (policy allows own rows). On sign-out the client deletes its token row.

### 1.20 Internal (not granted to `authenticated`)
- `process_day_closures()` — cron, see §3.
- `recompute_streak(p_couple_id uuid)` — GR-035.
- `apply_stage_logic(p_couple_id uuid)` — GR-020..022.
- `app_now()`, `game_rules()`, `local_day(uid)`, `day_window(couple, day)`, `prepare_account_deletion(uid)`, `claim_push_batch(limit, lease_seconds)` — exist since 0150 (service role only, except `app_now`).
- `enqueue_push(p_user uuid, p_couple_id uuid, p_type text, p_title text, p_body text, p_payload jsonb, p_collapse text, p_dedupe text)` — applies GR-080..084 (cap, quiet hours → `send_after`, opt-outs, dedupe via unique index with `ON CONFLICT DO NOTHING`).
- `user_has_plus(uid)` / `couple_has_plus(cid)` — GR-060.
- `refresh_cover_tokens()` — GR-033, called by the processor.

## 2. `get_home_state()` response shape

```jsonc
{
  "server_time": "2026-11-20T09:12:44Z",
  "me": { "id": "uuid", "display_name": "Ayla", "timezone": "Europe/Istanbul", "avatar_color": 2,
          "local_day": "2026-11-20", "cover_tokens": 2, "has_plus": false },
  "partner": { "id": "uuid", "display_name": "Sam", "timezone": "America/New_York", "avatar_color": 5,
               "local_day": "2026-11-20", "local_time": "01:12" } | null,
  "couple": { "id": "uuid", "status": "active", "paused_until": null,
              "current_streak": 4, "best_streak": 4, "activated_at": "…" },
  "creature": { "name": "Mochi", "species": "blobby", "stage": 1, "xp": 87, "state": "awake",
                "mood": "waiting", "next_stage_xp": 200, "prev_stage_xp": 50,
                "stage_locked_by_plus": false },
  "pending_invite": { "code": "K7MQ2XJD", "url": "https://…/i/K7MQ2XJD", "expires_at": "…" } | null,
  "today": {
    "day": "2026-11-20", "status": "open", "closes_at": "…",
    "me_done": true, "partner_done": false,
    "goals": [
      { "id": "uuid", "kind": "shared", "title": "10 min call", "emoji": "📞", "verification": "honor",
        "owner_id": null,
        "me_checked_in": true, "partner_checked_in": false,
        "my_checkin": { "id": "uuid", "xp_awarded": 2, "proof_path": null } | null,
        "partner_checkin": { "id": "uuid", "proof_path": "…" | null } | null,
        "nudged_today": false }
    ]
  },
  "partner_goals_today": [
    { "id": "uuid", "title": "Workout", "emoji": "💪", "verification": "proof",
      "partner_checked_in": false, "nudged_today": false }
  ],
  "rescue": { "day": "2026-11-19", "rescue_ends_at": "…", "who_missed": "partner" } | null,
  "unread_nudges": [ { "id": "uuid", "goal_id": "uuid", "sticker_key": "hug", "from_name": "Sam", "created_at": "…" } ],
  "limits": { "personal_goals_max": 1, "shared_goals_max": 1, "personal_used": 1, "shared_used": 1 },
  "config": { "stage_thresholds": [ … ], "free_max_stage": 3 }
}
```
Rules: `today.goals` lists shared goals and MY personal goals that are scheduled for MY local weekday. The partner's personal goals are listed separately in `partner_goals_today` (scheduled for the partner's own local weekday) so Home can show partner progress and allow nudging. Partner check-ins are matched on **my** `local_day` label (see GR-002). `me.has_plus` is **couple-level** (GR-060), not just the caller's own subscription. All timestamps are ISO-8601 UTC; all dates are `yyyy-MM-dd`.

## 3. Cron jobs (`pg_cron`, defined in migration `…_cron.sql`)

| Job | Schedule | Action |
|---|---|---|
| `process_day_closures` | `*/5 * * * *` | `select public.process_day_closures();` |
| `enqueue_morning_reminders` | `* * * * *` | `select public.enqueue_morning_reminders();` |
| `dispatch_push` | `* * * * *` | `select net.http_post(url := '{SUPABASE_FUNCTIONS_URL}/dispatch-push', headers := jsonb_build_object('Authorization','Bearer '||'{SERVICE_ROLE_KEY}'), body := '{}'::jsonb);` (store URL/key via Vault or `app_config`-like secret table; never commit values) |
| `purge_old_data` | `0 3 * * *` | delete `invite_attempts` older than 7 days; delete `push_outbox` sent > 30 days ago; delete expired unused `invites` older than 30 days |

### `process_day_closures()` algorithm
```
refresh_cover_tokens()
for each couple c where status in ('pending','active','solo'):
    members := present members of c
    # 1. Ensure rows exist for every day from c.last_processed_day+1 up to "yesterday of the latest-tz member"
    for D in missing days (up to last_closable_day, GR-004/K3): insert couple_days(D) with status = paused if D inside any pause window else 'open'; (closes_at, rescue_ends_at) = day_window(c.id, D)
    # 2. Transition by time
    for each row r with status='open' and now() >= r.closes_at:
        if r is complete -> (already complete)            # defensive
        elif status active and cardinality(r.done_user_ids) = 1 -> 'partial_rescuable'; enqueue rescue_available (GR-086)
        else -> 'missed'
    for each row r with status='partial_rescuable' and now() >= r.rescue_ends_at: -> 'missed'
    # 3. After any change: recompute_streak(c.id); apply sleep rule (GR-050)
    # 4. Advance last_processed_day = newest day whose status is terminal (complete, covered, missed, paused)
    # 5. If last_closable_day >= paused_until: clear paused_until, event resumed (no owner timezone)
```
Must be idempotent and safe to run concurrently (use `FOR UPDATE SKIP LOCKED` on couples). Process in batches (≤200 couples per run) ordered by `last_processed_day`.

### `enqueue_morning_reminders()`
For each profile with `notif_morning_enabled`, an open couple that is not paused/archived, ≥1 goal scheduled on the user's local weekday, user's local time within `[notif_morning_local_time, +10 min)` → `enqueue_push(type='morning_reminder', dedupe='morning:{uid}:{local_day}')`. Copy rotates through the strings in `11-copy-and-design.md`.

## 4. Edge Functions (`supabase/functions/*`, TypeScript, Deno)

### 4.1 `dispatch-push` (invoked every minute by cron; also invoked directly after high-priority enqueue if desired)
- Auth: require header `Authorization: Bearer <service role key>`; else 401.
- Call `rpc('claim_push_batch', {p_limit: 100, p_lease_seconds: 120})` (service role). It leases rows (`claimed_until`, `attempts+1`) and returns each row with the user's device tokens; the lease must be longer than the 60 s cron interval. Expired leases are claimed again; `attempts = 5` rows are dead and purged after 30 days.
- For each row load the user's `device_tokens`. For each token send an APNs HTTP/2 request: `POST https://api.push.apple.com/3/device/{token}` (use `api.sandbox.push.apple.com` when `environment='sandbox'`), headers `authorization: bearer <JWT>`, `apns-topic: <APNS_BUNDLE_ID>`, `apns-push-type: alert`, `apns-priority: 10` (5 for `morning_reminder`), `apns-collapse-id`. JWT is ES256 signed with the `.p8` key (`APNS_KEY_ID`, `APNS_TEAM_ID`), cached for ≤ 50 minutes.
- Body: `{"aps":{"alert":{"title":…,"body":…},"sound":"default","thread-id":"<couple-or-type>","mutable-content":1,"content-available":1},"hatchling":{"type":…,"deeplink":"hatchling://home", …payload}}`.
- Response handling: 200 → set `sent_at`, `claimed_until = null`; `410` or `400 BadDeviceToken` → delete the token; other 4xx/5xx → `last_error`, `claimed_until = null` (attempts already counted by the claim).
- Silent refresh push (for widgets): when a partner's check-in occurs, ALSO send a `content-available:1` background push (`apns-push-type: background`, `apns-priority: 5`) with `{"hatchling":{"type":"refresh"}}`; the app refreshes `get_home_state` and reloads widget timelines (see 06).

### 4.2 `revenuecat-webhook`
- Verify `Authorization` header equals env `REVENUECAT_WEBHOOK_AUTH` (constant-time compare).
- Handle event types: `INITIAL_PURCHASE, RENEWAL, PRODUCT_CHANGE, NON_RENEWING_PURCHASE, UNCANCELLATION, CANCELLATION, EXPIRATION, BILLING_ISSUE, SUBSCRIPTION_PAUSED, TRANSFER`.
- `app_user_id` is the Supabase auth user id (UUID). Ignore events whose `app_user_id` is not a UUID/known profile (anonymous ids).
- Upsert `user_entitlements`: `plus = true` while `expiration_at_ms > now` (and not `EXPIRATION`); store `product_id`, `expires_at`, `will_renew` (false on CANCELLATION), `environment`.
- After upsert call `apply_stage_logic(couple_id)` for the user's couple.
- Return 200 for handled/ignored events, 5xx only for transient failures (RevenueCat retries).

### 4.3 `delete-account`
- Auth: user JWT. Steps: (1) `rpc('prepare_account_deletion', {p_uid})`: an `active` couple becomes `solo` for the partner, a couple left without members is archived, unused invites expire, unsent pushes are removed; (2) delete the user's proof photos from storage (list `proofs/{couple_id}/{user_id}/`); (3) delete `device_tokens`; (4) if the user has an Apple identity, revoking the Apple token is REQUIRED (App Review): the body is `{ apple_authorization_code?: string }`; without a code, respond `400 ERR_APPLE_REAUTH_REQUIRED`; exchange the code at `appleid.apple.com/auth/token`, then call `auth/revoke` (client_secret = ES256 JWT from `APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY`, client_id = bundle id); if revoke fails the user is NOT deleted (`invalid_grant` -> `ERR_APPLE_REAUTH_REQUIRED`, transient -> 503); production fails fast when the Apple env is missing, local uses a mock. Order: prepare -> Apple revoke -> photos -> `deleteUser`; (5) `auth.admin.deleteUser(uid)` (cascades to profile and owned rows); (6) respond `{ok:true}`. Wrap steps so partial failure is retryable (idempotent).
- The partner's goals/check-ins authored by the deleted user disappear via `on delete cascade`; `couple_days.done_user_ids` keeps the old id, so "complete" is checked against `done_user_ids ∩ current members`; the couple history from the partner's view loses that user's check-ins (documented in privacy policy).

### 4.4 `export-data`
- Auth: user JWT. Returns a JSON bundle (`profile`, `couple`, `goals`, `checkins` authored by user, `events`) and signed URLs (1 h) for the user's proof photos. Rate-limit 3/day/user.

## 5. Realtime channels (client subscribes while foregrounded)
One channel `couple:{couple_id}` listening to `postgres_changes` on `goal_checkins`, `couple_days`, `creatures`, `nudges`, `goals`, `couple_events` with filter `couple_id=eq.{id}` (nudges: `to_user=eq.{uid}`). On any event the client re-fetches `get_home_state` (debounced 400 ms). Unsubscribe on background.

## 6. Environment variables / secrets
See `10-human-tasks.md`. Edge Functions read: `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID`, `APNS_PRIVATE_KEY`, `REVENUECAT_WEBHOOK_AUTH`, required in production `APPLE_CLIENT_ID`, `APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY`.
