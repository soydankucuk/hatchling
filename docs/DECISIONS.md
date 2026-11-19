# DECISIONS

Format: date · decision · why

- 2026-11-19 · Design language = the mercan/şeftali (coral/peach) palette shipped in the package (`11-copy-and-design.md`) · The package is the agreed source for this project.
- 2026-11-19 · Server region = Frankfurt (eu-central-1) · Closest to the target users and keeps data in the EU (GDPR).
- 2026-11-19 · No paywall in onboarding · Keep first-run friction low; the couple should feel the product before any ask.
- 2026-11-19 · Opus is used only for designing spec fixes and for the server security audit · Limited plan budget; everything else runs on Sonnet.
- 2026-11-19 · Apple Developer membership is bought after the iPhone foundation (M4) works · Avoid paying before there is something to run on a device.
- 2026-11-19 · Widget target includes `ios/DesignSystem/Creature` sources (per 09 M0) · The widget draws the creature with the same renderer as the app.
- 2026-11-19 · `swiftlint` and `swift-format` are not installed on this machine; they are only listed in `scripts/bootstrap.sh` · No new brew packages were allowed in M0; lint runs once installed.
- 2026-11-19 · M1 item 1: `couples.created_by`, `invites.created_by/accepted_by`, `couple_pauses.created_by`, `couple_days.covered_by` are `ON DELETE SET NULL`; `prepare_account_deletion(uid)` runs before `deleteUser` · Account deletion must not fail on FKs (App Review 5.1.1(v)). Addition: a solo couple whose last member is deleted is archived too (design only listed active->solo, pending->archived).
- 2026-11-19 · M1 item 2: photo read access goes through `can_view_proof(name)` (own folder, or attached check-in the viewer may see via `can_view_since`) · A later-joining partner must not see pre-join photos; malformed paths return false instead of raising.
- 2026-11-19 · M1 item 3: upload uses `upsert=false` (409 = success), no Storage UPDATE policy, delete only for own unattached files, insert only for open members of a non-archived couple · A shared photo must not be replaceable.
- 2026-11-19 · M1 item 4: `claim_push_batch(limit, lease_seconds)` leases rows via `push_outbox.claimed_until` · PostgREST cannot hold `FOR UPDATE` locks across calls; lease (120 s) must exceed the cron interval (60 s).
- 2026-11-19 · M1 item 5: `push_outbox.couple_id` (cascade) + pending index; `archive_couple` deletes the couple's unsent rows · Archiving must cancel pending pushes. `enqueue_push` and `archive_couple` do not exist yet: written in 0200, their pgTAP test (X/Y rows) moves there.
- 2026-11-19 · M1 item 6: Apple token revocation is required in `delete-account` (re-auth code, no stored refresh token) · Apple rule; docs 05 §4.3, 10 H5 updated. Edge Function code and Deno test belong to the Edge Function milestone, not the migration.
- 2026-11-19 · M1 item 9: single stage function `apply_stage_logic(couple_id)`; `apply_plus_stage_cap` is not used · One name across 03/05/09; written in 0200 (has_function/hasnt_function test goes there).
- 2026-11-19 · M1 item 10 (E1): `search_path = public, pg_temp` on all definer functions; default privileges closed for PUBLIC/anon/authenticated; RPC rule = revoke all + grant authenticated · Supabase otherwise opens new functions to every role.
- 2026-11-19 · M1 item 11: `app_now()` (override via `app.now_override`) and all time defaults use it; token month is the UTC month · CLAUDE.md rule 2; tests can time-travel.
- 2026-11-19 · M1 item 12: `cover_tokens` has no default and only `>= 0`; `invites.expires_at` default is `app_now() + game_rules.invite.ttl_days` (design said drop the default; keeping a config-based default makes the rule testable and safe) · Numbers come from config. Tests for `create_couple`/`accept_invite` token counts move to 0200.
- 2026-11-19 · M1 item 13: `closes_at = max_m(((D+1) + grace_hours) AT TIME ZONE tz_m)`, one calculation point `day_window`, `local_day(uid)`; processor horizon `last_closable_day`, no owner timezone; invite acceptance recomputes open days forward only · Removes the DST-night ambiguity. Only the helpers are in 0150; processor/accept_invite parts go to 0200/0300.
- 2026-11-19 · Break rule: "N days" includes today (`ends_on = starts_on + N - 1`, Soydan approved) · Matches how users count days; 03 GR-055 updated.
- 2026-11-19 · M1 items 7, 8, 14-17 not applied · The ceo report listing them was not in the repo.
- 2026-11-19 · Sinan (M1 audit) — to do in 0200/Edge Functions, not blockers: (a) `submit_checkin` must require `proof_path = couple_id/caller_uid/checkin_id.jpg` (else a user could attach a partner's unshared photo; add pgTAP test); (b) `delete-account` must take `p_uid` from the verified JWT, never from the request body; (c) `delete-account` step 2 must delete the user's photo files (DB does not) and be tested; (d) send function must not mark `sent_at` after the 120 s lease expires (or add APNs timeout) · Prevents double push and photo-link abuse.
