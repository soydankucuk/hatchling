# 03 — Game Rules (authoritative)

All rules here are implemented **server-side in Postgres (plpgsql)**. The client only displays results. Numbers live in `app_config.game_rules` (see the init migration) and MUST be read from there, never hard-coded in SQL or Swift. The client reads the same row for display text only (e.g. "50 XP to hatch").

Terminology: see `00-product-brief.md` glossary. Rule IDs (`GR-xxx`) are referenced by tests and the build plan.

---

## 1. Time model (read this first; most bugs live here)

**GR-001 — Local day.** Every check-in belongs to a `local_day` (a calendar `date`). The server computes it as `(now() AT TIME ZONE profiles.timezone)::date` for the acting user. **The client never sends a date it trusts.** The only client choice is `for_yesterday boolean` (GR-003).

**GR-002 — Couple day.** A *couple day* is identified by a calendar date label `D`. It is **complete** when BOTH members each have at least one check-in with `local_day = D` (each in their *own* local calendar). This is what makes long-distance couples across time zones work: partner A completing Nov 20 in Istanbul and partner B completing Nov 20 in New York is one complete couple day.

**GR-003 — Late check-in window.** A user may check in for *yesterday's* local date only until the same instant that closes yesterday for that user: local `(D+1) 00:00 + grace_hours` (K1; on DST nights this can differ from a plain "local clock before 03:00" by one hour). The client passes `for_yesterday = true`; the server verifies the window and rejects with `ERR_LATE_WINDOW_CLOSED` otherwise.

**GR-004 — `closes_at`.** When a `couple_days` row is created:
```
closes_at      = max over members m of ( ((D + 1)::timestamp + grace_hours * interval '1 hour') AT TIME ZONE m.timezone )
rescue_ends_at = closes_at + rescue_hours   -- real hours
```
Computed in one place: `public.day_window(couple_id, D)`; the member set is the open members when the row is created. The user's local date is `public.local_day(uid)`. On `accept_invite`, `closes_at`/`rescue_ends_at` of the couple's `open` days are recomputed with the new member set, forward only (`greatest`) (K4). The processor creates missing days up to `last_closable_day = min over members of (local date) - 1` (K3); "owner timezone" is never used.
(`(D+1)::timestamp AT TIME ZONE tz` yields the instant local midnight begins in `tz`.) For one-member couples use that member's timezone only.

Worked example (use as a pgTAP golden test): members in `Europe/Istanbul` (UTC+3) and `America/New_York` (UTC−5, Nov). Day `2026-11-20`:
- Istanbul midnight starting Nov 21 = `2026-11-20 21:00:00Z`
- New York midnight starting Nov 21 = `2026-11-21 05:00:00Z`
- `closes_at` = `2026-11-21 05:00:00Z + 3h` = **`2026-11-21 08:00:00Z`**
- `rescue_ends_at` = **`2026-11-22 08:00:00Z`**

**GR-005 — Timezone changes.** `update_timezone(tz)` validates `tz` against `pg_timezone_names`, rejects if changed less than `timezone_change_cooldown_hours` ago (`ERR_TZ_COOLDOWN`). The client calls it on launch/foreground when `TimeZone.current.identifier` differs from the stored value. Existing `couple_days.closes_at` are NOT recomputed.

**GR-006 — DST.** All conversions use Postgres time zone arithmetic (never fixed offsets). A 23h/25h day is still one calendar day.

---

## 2. XP

Config: `xp.honor=2`, `xp.proof=4`, `xp.shared_both_bonus=6`, `xp.day_complete_bonus=10`, `xp.solo_multiplier=0.5`, `xp.daily_xp_cap_per_user=24`.

**GR-010 — Check-in XP.** `base = (verification = 'proof') ? xp.proof : xp.honor`.

**GR-011 — Solo multiplier.** If the couple has fewer than 2 *present* members (status `pending` or `solo`) apply `floor(base * solo_multiplier)` with a minimum of 1. (Status `active` couples are never "solo" even if one partner is inactive.)

**GR-012 — Daily per-user cap.** Sum of `xp_awarded` for the user's check-ins on a `local_day` never exceeds `daily_xp_cap_per_user`. If a check-in would exceed it, award `0 < x ≤ remaining` (or 0). The check-in is still recorded and still counts toward "done".

**GR-013 — Shared goal bonus.** When the SECOND member checks in on the same shared goal for the same `local_day` label D, award `xp.shared_both_bonus` once to the creature (not attributed to a single member's cap). Record the goal id in `couple_days.shared_bonus_goals` so it is awarded at most once per goal per day.

**GR-014 — Day-complete bonus.** When a couple day first becomes `complete` through two members' check-ins, award `xp.day_complete_bonus` once (`couple_days.bonus_awarded = true`). `covered` days (GR-032) get no bonus. Solo multiplier applies (→ 5).

**GR-015 — XP is monotonic.** XP and `stage` never decrease. No undo on the server (client-side delayed commit handles accidental taps, see `04-screens.md` §Check-in).

---

## 3. Creature stages

Thresholds (cumulative XP, config `stage_thresholds`): stage 1 @ 50, stage 2 @ 200, stage 3 @ 700, stage 4 @ 1800. Stage 0 is the egg.

| Stage | Name | Visual | Unlock |
|---|---|---|---|
| 0 | Egg | egg with wobble | start |
| 1 | Hatchling | smallest blob | 50 XP |
| 2 | Pup | medium blob + ears | 200 XP |
| 3 | Buddy | large blob + ears + tail | 700 XP |
| 4 | Guardian | large + aura | 1800 XP, **Plus only** |

**GR-020 — Stage computation.** After every XP change: `target = highest stage whose threshold ≤ xp`. If the couple has no Plus member (GR-060) cap at `free_max_stage` (3). XP keeps accumulating beyond the cap; stage 4 is granted retroactively when Plus becomes active (`apply_stage_logic(couple_id)` is called by the RevenueCat webhook path and by `submit_checkin`; the stage never decreases (GR-015), so it stays 4 after Plus ends).

**GR-021 — Hatch.** Stage 0→1 inserts event `hatched`, sets `creatures.hatched_at`, enqueues push `hatched` to both members. Creature `name` is NULL until a member names it (`rename_creature`). The client shows a naming prompt if `stage >= 1 and name is null`.

**GR-022 — Evolve.** Any later stage increase inserts event `evolved` with payload `{from, to}` and enqueues push `evolved`. If XP jumps multiple stages at once (rare) emit one event per stage.

---

## 4. Day lifecycle and streaks

States (`day_status`): `open` → `complete` | `partial_rescuable` → `covered` | `missed`; plus `paused`.

**GR-030 — Row creation.** `couple_days(couple_id, D)` is created lazily on the first check-in for D, OR by the processor for any gap day (GR-040). Created with status `open` (or `paused` if D falls inside an active pause).

**GR-031 — Becoming complete.** After each check-in, if `done_user_ids` contains all present members of the couple (2 for `active`, 1 for `pending`/`solo`), set status `complete`, emit event `day_complete`, award GR-014 bonus, `recompute_streak`, and wake the creature if sleepy (GR-050).

**GR-032 — Cover (rescue).** When `closes_at` passes and the day is not complete, but exactly one member of an `active` couple has checked in, status becomes `partial_rescuable` for `rescue_hours`. During that window the member who DID check in may call `use_cover_token(D)`: requires `cover_tokens > 0`; sets status `covered`, `covered_by = caller`, decrements the caller's tokens, emits event `covered`, `recompute_streak`, wakes creature. No XP bonus. The member who did NOT check in cannot cover (the rescue is a gift from the partner).

**GR-033 — Cover token budget.** Each member has up to `cover_tokens_per_month` (2) tokens, set to `cover_tokens_per_month` on the first processor run in a new UTC month (`cover_tokens_reset_on`; the column has no default, the writer functions read the config). Unused tokens do not stack.

**GR-034 — Missed.** A day becomes `missed` when: (a) `closes_at` passed and nobody (or, for solo couples, the single member) checked in; or (b) `partial_rescuable` and `rescue_ends_at` passed.

**GR-035 — Streak recompute (single source of truth).** `recompute_streak(couple_id)` scans `couple_days` from the newest day backwards: count consecutive days whose status ∈ {`complete`, `covered`}, **skipping** `paused` days (neither counted nor breaking), stopping at the first `missed` day or at a missing row older than the first row. Writes `current_streak`, `best_streak = greatest(best_streak, current_streak)`, `last_complete_day`, and `missed_streak` (count of consecutive finalized `missed` days at the tail, ignoring `paused`; `open`/`partial_rescuable` days at the tail are ignored). Called after any status change. Idempotent.

**GR-036 — Streak milestones.** When `current_streak` newly equals a value in `streak_milestones`, insert event `streak_milestone {days}` once (dedupe by `(couple_id, type, payload->>'days')`).

---

## 5. Sleepy creature

**GR-050 — Fall asleep.** After `recompute_streak`, if `missed_streak >= sleep_after_missed_days` (2) and `creatures.state = 'awake'`: set `sleepy`, event `fell_asleep`, push `fell_asleep` to both (milestone class, not engagement).
**GR-051 — Wake.** The creature wakes (`awake`, event `woke_up`) when a day becomes `complete` or `covered` while sleepy. No other action is needed. The creature NEVER dies, shrinks, or loses XP.

---

## 6. Pause (break mode)

**GR-055 — Pause.** `pause_couple(days)` with `1 ≤ days ≤ pause.max_days (14)`; at most `pause.max_per_90_days (3)` pauses starting in the trailing 90 days (`ERR_PAUSE_LIMIT`). Only one active pause at a time. "N days" includes today: `starts_on` = caller's local today, `ends_on = starts_on + days - 1`, `paused_until = ends_on`. Sets `couples.paused_until` and inserts `couple_pauses`. Days with `starts_on ≤ D ≤ ends_on` are `paused` (today's row: `open` becomes `paused`, `complete` stays); the pause ends automatically once `last_closable_day ≥ ends_on` (event `resumed`); no missed days accrue; no engagement pushes are sent to either member. Check-ins are still allowed (and earn XP) during a pause. `resume_couple()` ends it early. Event `paused` / `resumed`.

---

## 7. Goals and limits

**GR-060 — Plus status.** A couple "has Plus" if ANY present member has `user_entitlements.plus = true AND (expires_at IS NULL OR expires_at > now())`.

**GR-061 — Goal limits.** Per couple, counting non-archived goals: Free = 1 shared + 1 personal *per member*; Plus = 3 shared + 3 personal *per member*. Enforced in `create_goal` with `ERR_GOAL_LIMIT`. Downgrade does NOT delete goals: extra goals stay active but no new ones can be created until under the limit.

**GR-062 — Goal schedule.** `days_of_week` uses ISO numbering (1=Mon … 7=Sun) evaluated in the viewer's local calendar. A goal not scheduled on D is not shown for D and cannot be checked in (`ERR_GOAL_NOT_SCHEDULED`).

**GR-063 — Verification.** `honor`: tap only. `proof`: requires `proof_path` pointing to an uploaded object under `{couple_id}/{user_id}/{checkin_id}.jpg` that exists in storage (verify via `storage.objects`). A goal's verification is fixed at creation (editable only while it has zero check-ins).

**GR-064 — One check-in per goal per user per day.** Enforced by the unique index; a duplicate submission with the SAME `checkin_id` returns the original result (idempotent); with a DIFFERENT id returns `ERR_ALREADY_CHECKED_IN`.

---

## 7b. Nudges

**GR-070 — Nudge.** A member may nudge the partner about a specific goal the partner has not completed today (partner's `local_day`), once per `(from_user, goal_id, local_day)`. Only the 5 sticker keys are allowed (`cheer, hug, you_got_this, miss_you, proud`). Nudges cannot be sent when the couple is paused, not `active`, or the target goal is archived. The recipient's goal owner must be the partner or the goal must be shared. Nudge push counts toward the engagement cap (GR-081). If the cap blocks the push, the nudge row is still created and shown in-app; the API response includes `push_delivered:false`.

---

## 8. Push rules (enqueue-time enforcement)

**GR-080 — Classes.** *Engagement*: `nudge`, `partner_checked_in`, `morning_reminder`. *Milestone*: `hatched`, `evolved`, `rescue_available`, `partner_joined`, `fell_asleep`. *Silent*: `refresh` (background push for widget/Home refresh; no alert; exempt from caps and quiet hours; at most one per recipient per 60 s, dedupe key `refresh:{user}:{minute}`).
**GR-081 — Cap.** At most `push.max_engagement_per_local_day` (2) engagement pushes per recipient per recipient-local day; excess engagement pushes are dropped at enqueue. Milestone pushes bypass the cap but at most 2 per recipient per local day.
**GR-082 — Quiet hours.** Pushes are never sent between `22:00` and `07:00` recipient-local; they are scheduled for `07:00` (`send_after`). Exception: none.
**GR-083 — Opt-outs.** `morning_reminder` respects `notif_morning_enabled` + `notif_morning_local_time`. `partner_checked_in` respects `notif_partner_enabled`. Nudges and milestones are always allowed (system permission still applies).
**GR-084 — partner_checked_in.** Enqueued on a user's FIRST check-in of the local day, to the partner, only if the partner has not yet checked in that day and the couple is `active` and not paused; at most once per `(recipient, local_day)`.
**GR-085 — morning_reminder.** Generated by the minute cron: for each user whose local time just passed `notif_morning_local_time` and who has ≥1 goal scheduled today and no push of this type today (dedupe key `morning:{user}:{local_day}`), skipping paused couples and archived/no couple.
**GR-086 — rescue_available.** Sent only to the member who DID check in when the day enters `partial_rescuable` and they have ≥1 cover token.

---

## 9. Mood (derived, for display)

Computed in `get_home_state` (not stored):
1. stage 0 → `egg`
2. creature `sleepy` → `sleepy`
3. today's day complete (both done) → `celebrating`
4. exactly one member done today → `waiting`
5. else → `happy`

---

## 10. Required automated tests (pgTAP, `supabase/tests/`)

| ID | Scenario | Expected |
|---|---|---|
| T-GR-001 | Istanbul+New York closes_at example in GR-004 | exact timestamps shown |
| T-GR-002 | Both members check in D (own local D) | day `complete`, +10 bonus, streak 1 |
| T-GR-003 | Only A checks in, time passes closes_at | `partial_rescuable`; push `rescue_available` to A |
| T-GR-004 | A covers within window | `covered`, A tokens 2→1, streak counts, creature wakes if asleep |
| T-GR-005 | Rescue window expires | `missed`; streak 0 |
| T-GR-006 | Two missed days in a row | creature `sleepy`; push `fell_asleep` |
| T-GR-007 | Complete day after sleep | creature `awake`; event `woke_up` |
| T-GR-008 | Pause covering 3 days then resume | those days `paused`; streak not broken |
| T-GR-010 | Duplicate `checkin_id` | same result, no double XP |
| T-GR-011 | XP cap per user per day | never exceeds 24 |
| T-GR-012 | Stage thresholds incl. free cap at stage 3 and Plus retro-unlock | per GR-020 |
| T-GR-013 | Solo couple (pending) check-in | XP halved, min 1; day complete with one member |
| T-GR-014 | Streak recompute after late cover merging two runs | single merged streak |
| T-GR-015 | `for_yesterday` before 03:00 allowed, after rejected | per GR-003 |
| T-GR-016 | Nudge twice same goal/day | second raises `ERR_NUDGE_LIMIT` |
| T-GR-017 | Third engagement push in a local day | dropped |
| T-GR-018 | Goal limit free/Plus | per GR-061 |
| T-GR-019 | RLS: partner cannot read pre-join check-ins/events | zero rows |
| T-GR-020 | RLS: authenticated user cannot INSERT/UPDATE game tables directly | permission denied |
