# 09 — Build Plan (ordered milestones)

**How to use this file:** Work strictly in order. Each milestone is one or more PR-sized commits. For each milestone: (1) read the listed docs, (2) write tests first where noted, (3) implement, (4) run the checks, (5) tick the checkboxes in this file (edit it: `- [x]`), (6) commit with a Conventional Commit message, (7) note decisions in `docs/DECISIONS.md`.

**Environment detection (do this in M0):** run `uname`, `which xcodebuild xcodegen supabase deno swift`.
- On **Linux / no Xcode:** do M0–M3 fully (backend is verifiable). For Swift milestones write the code but mark them `UNVERIFIED (no Xcode)` in this file; only run `swift build` for pure-Swift packages if possible. Tell the human which milestones still need compilation on a Mac.
- On **macOS with Xcode:** run everything.

**Global Definition of Done (every milestone):** builds without warnings in app code · all tests pass · SwiftLint clean · no TODO without an issue note in `DECISIONS.md` · no secrets committed · docs updated if behavior differs from spec · accessibility labels on new UI · analytics events from 07 wired for the feature · strings in `Localizable.xcstrings`.

---

## M0 — Bootstrap
**Docs:** 01, 10. 
- [x] `git init`; `.gitignore`; `README.md` (setup steps for macOS dev: prerequisites, `xcodegen`, `supabase start`, running tests, env files).
- [x] Create folder layout from 01 §2 (empty placeholders with `.gitkeep`).
- [x] `project.yml` from 01 §4 (+ widget target sources include `ios/DesignSystem/Creature`); `ios/Config/*.xcconfig` + example; `.env.example`; `.swiftlint.yml`; `.swift-format`.
- [x] `scripts/check-secrets.sh`, `scripts/bootstrap.sh` (installs brew deps if on macOS: xcodegen, swiftlint, supabase/tap/supabase, deno).
- [x] Copy `supabase/` from this package unchanged; `docs/assets/GoalTemplates.json` → `ios/Resources/GoalTemplates.json`.
- [ ] `docs/DECISIONS.md` created (format: date · decision · why).
**Accept:** `xcodegen generate` succeeds (macOS); `supabase start` + `supabase db reset` applies the two provided migrations with no errors (Docker needed); repo has no secrets.

## M1 — Database part 1 (accounts, couples, goals)
**Docs:** 02, 03 §1/§7, 05 §0–1.1–1.3, 1.5–1.8, 1.13, 1.16.
- [x] Test harness: `supabase/tests/00_helpers.test.sql` (`tests.make_user(tz)`, `tests.act_as(uid)`, `public.app_now()` override per 02 §5). 
- [x] Migration `…0200_functions_core.sql` part A: `app_now()`, `is_couple_member`-based helpers already exist; implement `create_couple`, `regenerate_invite`, `peek_invite`, `accept_invite`, `create_goal`, `update_goal`, `archive_goal`, `reorder_goals`, `rename_creature`, `update_timezone`, `user_has_plus`, `couple_has_plus`.
- [x] pgTAP: invites (valid, expired, used, own, rate-limited), one-couple-per-user, goal limits Free vs Plus, personal vs shared permissions, timezone validation + cooldown.
**Accept:** `supabase test db` green; each function has `revoke/grant` statements.

## M2 — Game core (the heart)
**Docs:** 03 (all), 05 §1.9–1.18, §2.
- [ ] Implement `submit_checkin`, `recompute_streak`, `apply_stage_logic`, `enqueue_push`, `send_nudge`, `mark_nudges_read`, `use_cover_token`, `pause_couple`, `resume_couple`, `archive_couple`, `get_home_state`, `get_memory`, `get_memory_for_couple`, `list_past_couples`.
- [ ] pgTAP for **every** row of 03 §10 (T-GR-001 … T-GR-020), using `app_now()` time travel, including the Istanbul/New York example.
- [ ] Add index from 02 §3 for memory.
**Accept:** all T-GR tests green; a scripted "30-day simulation" test (`tests/sim_30_days.sql`) with two users in different time zones, one missed day covered and one lapse causing sleep, ends with expected XP, stage, streak numbers asserted.

## M3 — Cron & push backend
**Docs:** 03 §8, 05 §3–4.1, 06 §2.
- [ ] Migration `…0300_cron.sql`: `process_day_closures`, `enqueue_morning_reminders`, `refresh_cover_tokens`, schedules (`cron.schedule`) guarded by `if exists extension pg_cron`.
- [ ] Edge Function `dispatch-push` + `_shared/apns.ts` (ES256 JWT via WebCrypto, HTTP/2 fetch) + Deno tests with a mocked fetch.
- [ ] pgTAP for processor idempotency (running twice changes nothing), concurrency safety (skip locked), pause handling, morning reminders dedupe, cap and quiet hours.
- [ ] `scripts/send-test-push.sh`.
**Accept:** tests green; running `select process_day_closures()` repeatedly is a no-op after the first run.

## M4 — iOS foundation
**Docs:** 01 §3–§5, 04 §0, 11 (tokens).
- [ ] `AppConfig`, `Log`, `AppError`/`ServerErrorCode`, DTO models for every JSON in 05 §1–2 (decode fixtures from `docs/assets/fixtures/*.json` if present, else create fixtures from 05 §2).
- [ ] `BackendClient` protocol + `LiveBackendClient` (supabase-swift) + `MockBackendClient` with deterministic fixtures.
- [ ] `AppEnvironment`, `SessionStore`, `AuthService` (Sign in with Apple nonce flow + email OTP), keychain via SDK, `RootView` routing skeleton.
- [ ] Design system: tokens (colors, type, spacing, radius, motion), components (PrimaryButton, SecondaryButton, Card, ProgressBar, Chip, AvatarDot, Toast + `ToastCenter`, EmptyState, SkeletonView), `Haptics`.
- [ ] `CreatureView` + `BlobCreatureRenderer` per 11 §3 with SwiftUI previews for all stage×mood combos.
- [ ] Unit tests: DTO decoding, `ServerErrorCode` mapping, toast queue, config validation.
**Accept:** app launches to Welcome with the mock environment (`-UITest`); previews render all creature states; tests green.

## M5 — Onboarding & couple setup
**Docs:** 04 §1, 05 §1.1–1.3, 01 §3.3 (deep links).
- [ ] Welcome pager, Sign-in, Profile setup, Egg setup (create/join), Invite screen, Notification priming (permission + token registration), First goals screen (templates).
- [ ] `DeepLinkRouter` (scheme + universal link) with pending-code persistence and `peek_invite` preview.
- [ ] `web/` invite landing page + `apple-app-site-association` file (content in 10).
- [ ] UI test: full onboarding with mock backend (create egg path and join-with-code path).
**Accept:** both paths reach Home in the mock environment; against local Supabase a real email-OTP sign-in and egg creation work on simulator (use Inbucket at `localhost:54324` for OTP).

## M6 — Home, check-in (honor), realtime
**Docs:** 04 §2–§3.1, 03, 06 §1.1 (snapshot writing hook).
- [ ] `HomeStore` (cache, refresh, optimistic updates), `HomeView` + all states/banners, streak sheet, creature speech lines.
- [ ] `CheckinQueue` with persistence, backoff, idempotency, `pendingUndo` state; 5-second undo toast.
- [ ] `CoupleRealtime` subscription + debounced refresh.
- [ ] Partner-day hint logic ("Sam's day starts in 3h") with unit tests using a `Clock` protocol.
- [ ] Unit tests: queue (retry, drop on non-retryable, persistence across relaunch), HomeStore optimistic revert, mood mapping.
**Accept:** with two simulators (or one simulator + SQL-driven partner actions) check-ins update both Homes within ~2 s; offline airplane-mode test: check in offline, reconnect, state converges, no double XP.

## M7 — Proof check-ins, nudges, cover, Goals tab
**Docs:** 04 §3.2–3.4, §4, 03 GR-063/GR-070, 01 §3.6.
- [ ] `ImageProcessor` (+ tests incl. GPS stripping), Proof sheet (camera + `PhotosPicker`), upload step in queue.
- [ ] Nudge sheet, Cover sheet, rescue/nudge banners.
- [ ] Goals tab: list, reorder, archive, editor, limit counters and paywall hook (paywall stub until M11).
**Accept:** photo path works end to end against local Storage (partner can view via signed URL; non-member cannot); Free limits enforced with correct error handling.

## M8 — Memory, Evolution, share card
**Docs:** 04 §5, §7, 05 §1.17.
- [ ] Memory timeline with pagination, proof viewer, milestone cards, report flow (inserts `reports`).
- [ ] Evolution/Hatch screen, Name creature sheet, share card via `ImageRenderer` (1080×1350), seen-event tracking.
**Accept:** hatching and evolving triggered in the mock and against the local DB show the right screens exactly once; share card contains no partner names/photos (unit test on the view model data).

## M9 — Settings & lifecycle
**Docs:** 04 §6, 05 §1.14–1.15, 4.3, 4.4, 06 §2.
- [ ] Us tab complete: partner card, rename, notification prefs, break mode, archive couple, past couples (read-only Memory), export, delete account, support, review prompt rules, analytics opt-out toggle.
- [ ] Edge Functions `delete-account`, `export-data` + tests.
- [ ] Push registration/handling (`AppDelegate`, `UNUserNotificationCenterDelegate`), foreground rules, deep link routing from notification taps.
**Accept:** delete account removes DB rows + storage objects (verify with SQL); partner becomes `solo` couple and keeps access; archive flow leaves both with readable history and lets each start a new egg.

## M10 — Widgets
**Docs:** 06 §1.
- [ ] `WidgetSnapshot`, `SnapshotStore`, `HomeStore` writing hook, widget target with Small/Medium/Lock widgets, locked state, stale state, previews, BG refresh task, silent-push handler.
**Accept:** widgets render all fixtures; snapshot round-trip tests; staleness logic unit-tested with `Clock`.

## M11 — Plus
**Docs:** 07 §1, 05 §4.2, 04 §8.
- [ ] RevenueCat configuration + `EntitlementStore` + login/logout wiring, native paywall, StoreKit config file with the two products, restore flow.
- [ ] `revenuecat-webhook` Edge Function (+ Deno tests with sample payloads), call `apply_stage_logic`.
- [ ] Gating: goal limits (server), stage cap UI, widget lock, `has_plus` display.
**Accept:** purchase in StoreKit testing unlocks Plus locally immediately; a simulated webhook payload flips `user_entitlements` and lifts the stage cap server-side (pgTAP/Deno test); partner sees Plus after refresh.

## M12 — Observability, polish, compliance
**Docs:** 07 §2–3, 08, 11.
- [ ] PostHog `AnalyticsService` + typed events; Sentry init with scrubbing; analytics SQL views migration.
- [ ] `PrivacyInfo.xcprivacy` for app + widget; `Localizable.xcstrings` complete; empty/error states audit; Dynamic Type & VoiceOver pass; Reduce Motion pass; haptics pass.
- [ ] Performance: cold start < 1.5 s on iPhone 12 class; Home first render from cache < 300 ms; no main-thread image decoding of proof photos (use downsampling).
**Accept:** accessibility audit notes in `DECISIONS.md`; Instruments sanity pass noted; analytics events fire in a debug console log.

## M13 — Release readiness
**Docs:** 08 §5, 10.
- [ ] GitHub Actions: macOS build/test, Ubuntu `supabase test db` + `deno test`.
- [ ] README final; `docs/RELEASE_CHECKLIST.md` (TestFlight steps, App Review notes, demo account).
- [ ] Final full test run, lint, secret scan.
**Accept:** CI green; a human can follow README from a clean machine to a running simulator build in < 30 minutes.

---

## Cross-cutting rules while building
- When a spec is ambiguous, choose the simplest option consistent with 00 §2 principles, write it in `DECISIONS.md`, continue. Ask the human only for items in `10-human-tasks.md` (credentials, accounts, art).
- Never implement anything listed under "Explicitly out of MVP" (00 §4).
- Keep the iOS and SQL implementations of numbers in sync by reading `app_config.game_rules`; never duplicate constants.
- Keep functions small; put pure logic in testable units (Swift: `GameDisplayLogic`; SQL: small helper functions; TS: pure modules).
- Commit early and often; one concern per commit.
