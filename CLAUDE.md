# CLAUDE.md — Hatchling

You are building **Hatchling** (working name): an iOS app where two people (couples, long-distance couples, best friends) complete small daily goals and grow one shared creature together. Stack: native iOS (SwiftUI, iOS 17+) + Supabase (Postgres, Auth, Storage, Realtime, Edge Functions) + RevenueCat + PostHog + Sentry.

This repository starts as a **specification package**. Your job is to implement it, milestone by milestone, with tests. The human owner is a solo founder who will review and run builds; they cannot answer deep technical questions quickly, so decide sensibly and document decisions.

## Read order (do this before writing any code)
1. `docs/00-product-brief.md` — what and why, principles, MVP scope, **what is out of scope**.
2. `docs/09-build-plan.md` — the ordered milestones. **Your task list.**
3. For the milestone you are on, the docs it lists. Full index:
   - `01-architecture.md` stack, repo layout, iOS architecture, `project.yml`
   - `02-database.md` + `supabase/migrations/*.sql` data model and RLS (already written)
   - `03-game-rules.md` **authoritative game logic** (rule ids GR-xxx, tests T-GR-xxx)
   - `04-screens.md` every screen, state and flow
   - `05-backend-api.md` RPCs, Edge Functions, cron, error codes, JSON shapes
   - `06-widgets-and-notifications.md`
   - `07-monetization-analytics.md`
   - `08-security-privacy-compliance.md`
   - `10-human-tasks.md` credentials and external setup (what you must NOT block on)
   - `11-copy-and-design.md` tokens, creature drawing spec, **all UI strings**
   - `docs/assets/GoalTemplates.json`

If two docs conflict: `03-game-rules.md` wins for game logic, `05-backend-api.md` for API shapes, `04-screens.md` for UI behavior, `09-build-plan.md` for scope/order. Record the conflict and your resolution in `docs/DECISIONS.md`.

## Non-negotiable rules
1. **Server is authoritative.** XP, stages, streaks, days, tokens are computed in Postgres functions. The client NEVER writes game tables and NEVER sends dates it expects the server to trust. Direct DML on game tables is revoked; do not "fix" a failing client call by loosening grants.
2. **All time-dependent SQL uses `public.app_now()`**, not `now()`, so tests can time-travel. All day logic follows `03 §1` (local days, couple days, grace, rescue).
3. **No secrets in git.** Never commit `.env`, `Secrets.xcconfig`, `.p8` keys, service-role keys, or tokens. Never put the service-role key in the iOS project.
4. **No scope creep.** Do not build anything listed under "Explicitly out of MVP" in `00 §4`. Do not add SDKs not listed in `01 §1` (especially no ad/attribution SDKs).
5. **Numbers come from config.** Game constants live in `app_config.game_rules`. Do not hard-code XP, thresholds, limits, or windows in SQL, Swift or TS.
6. **Strings come from the catalog.** UI text uses keys from `11 §5` in `Localizable.xcstrings`. No hard-coded user-facing strings, no sentence concatenation.
7. **Tests are part of the feature.** Game rules → pgTAP (`supabase/tests`). Edge Functions → Deno tests. Swift logic → unit tests with `MockBackendClient`. A milestone is not done until its tests pass.
8. **Privacy by design.** Strip EXIF from photos, never log tokens/emails/names/photo paths, no PII in analytics, private storage bucket only. See `08`.
9. **Don't invent product behavior.** If something is unspecified, choose the simplest behavior consistent with the principles in `00 §2`, implement it, and log it in `docs/DECISIONS.md`.
10. **Don't block on humans.** For credentials/accounts/art use placeholders, mocks and `AppConfig` (see `10 §5`) and continue.

## Environment detection (first thing in M0)
Run: `uname -a; which xcodebuild xcodegen swiftlint supabase deno docker`.
- macOS + Xcode present: do everything; run the iOS build and tests.
- No Xcode (Linux/cloud): complete backend milestones M0–M3 fully (they are verifiable), write Swift code for later milestones carefully, mark them `UNVERIFIED (no Xcode)` in `docs/09-build-plan.md`, and tell the human exactly which milestones need compilation on a Mac.

## Commands (create wrappers in `scripts/` during M0)
```
# project
brew bundle || scripts/bootstrap.sh          # tools (macOS)
xcodegen generate                            # generates Hatchling.xcodeproj (never commit it)
# backend
supabase start                               # local stack (needs Docker)
supabase db reset                            # apply migrations + seed
supabase test db                             # pgTAP tests
supabase functions serve                     # Edge Functions locally
deno test --allow-env supabase/functions     # Edge Function unit tests
# iOS
xcodebuild -scheme Hatchling -destination 'platform=iOS Simulator,name=iPhone 15' test
swiftlint --strict && swift-format lint -r ios
# hygiene
scripts/check-secrets.sh
```

## Code conventions
- **Swift:** SwiftUI, `@Observable` view models marked `@MainActor`, async/await, no Combine unless needed, no singletons except explicit stores in `AppEnvironment`. Protocol-oriented services with live/mock implementations. `Clock` abstraction for any time logic. `os.Logger` only (no `print`). No force unwraps/`try!` outside tests and previews. Files ≤ ~300 lines; extract subviews. Every view has a `#Preview`.
- **SQL:** snake_case; one migration per concern; migrations are append-only after being applied anywhere shared. Functions: `security definer`, `set search_path = public, pg_temp`, explicit grants, input validation, `raise exception 'ERR_…' using errcode='P0001'`.
- **TypeScript (Deno):** strict mode, small pure modules + thin handlers, typed env access (fail fast), no `any`.
- **Git:** Conventional Commits (`feat:`, `fix:`, `test:`, `docs:`, `chore:`), small commits, one concern each. Never rewrite pushed history.
- **Naming:** use the glossary in `00 §3` (Couple, Partner, Creature, Goal, Check-in, Couple day, Cover token, Nudge, Memory, Break, Plus).

## Working loop (per milestone)
1. Read the milestone's docs fully. 2. Write the tests (or fixtures) first where the plan says so. 3. Implement. 4. Run all checks (tests, lint, secret scan). 5. Tick the milestone checkboxes in `docs/09-build-plan.md`. 6. Update `docs/DECISIONS.md`. 7. Commit. 8. Give the human a **short status** (what works, what you stubbed, what they must do next from `10`).

## Definition of Done (every milestone)
Builds without app-code warnings · tests green · lint clean · no secrets · accessibility labels on new UI · analytics events from `07 §2` wired · strings localized · docs updated where behavior differs · a note in `DECISIONS.md` for every judgment call.

## When you are unsure
Prefer the boring, well-documented option. Prefer fewer moving parts. Prefer failing loudly in DEBUG and gracefully in Release. If a requirement seems wrong or dangerous (security, privacy, App Review), stop, explain in `DECISIONS.md`, implement the safest interpretation, and flag it to the human in your status message.
