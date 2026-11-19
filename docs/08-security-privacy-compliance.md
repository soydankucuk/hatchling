# 08 — Security, Privacy, Compliance

## 1. Threat model (what we defend against)
| Threat | Mitigation |
|---|---|
| User reads another couple's data | RLS on every table; membership helper functions; pgTAP tests T-GR-019/020 and storage policy tests |
| User forges XP/streak/stage | Clients cannot write game tables; all logic in definer functions; server computes `local_day`; per-user daily XP cap |
| Invite code guessing/enumeration | 8-char codes from a 31-symbol alphabet (~8.5e11), single-use, 7-day expiry, ≤ 5 failed attempts/hour/user, constant-ish error (`ERR_INVITE_INVALID`) for all failures |
| Partner sees history from before they joined | `can_view_since` policy on `goal_checkins`, `couple_events` |
| Photo leakage | Private bucket; path-scoped storage RLS; signed URLs ≤ 1 h; EXIF/GPS stripped client-side; deleted on account deletion |
| Abusive photo content | Report flow (`reports` table) + terms; human review via Supabase dashboard; archiving ends sharing; minimum age 16 |
| Push abuse/spam | Server-side cap & dedupe; only sticker keys; quiet hours |
| Service-role key leak | Key only in Edge Function secrets/CI; never in iOS bundle, repo or logs |
| Replay/duplicate submissions | Client-generated `checkin_id` + unique constraints |
| Account takeover | Apple/OTP auth; short OTP expiry (10 min, configured in Supabase); session in Keychain (supabase-swift default) |

## 2. Backend security rules (MUST)
1. Every table has RLS enabled. Tables with no policy (`invite_attempts`, `push_outbox`) are service-only.
2. Every function: `SECURITY DEFINER`, `set search_path = public, pg_temp`, no `EXECUTE`/dynamic SQL, validates inputs (length, enum membership, ranges), uses `auth.uid()` — never a client-supplied user id.
3. Explicit `REVOKE ALL ... FROM PUBLIC; GRANT EXECUTE ... TO authenticated` per RPC.
4. Edge Functions verify caller (JWT or shared secret) before any work; return generic errors; never echo secrets.
5. Secrets via Supabase secrets / Vault; `.env` and `Secrets.xcconfig` are git-ignored; add a pre-commit check that fails if the string `service_role` or a JWT-looking token appears in tracked files (script `scripts/check-secrets.sh`).
6. CORS: Edge Functions that are server-to-server (`dispatch-push`, `revenuecat-webhook`) reject browser origins; `delete-account` and `export-data` allow no CORS (native app only).
7. Rate limits: invite attempts (DB), export (3/day), nudges (unique per goal/day), cron-only heavy jobs.

## 3. iOS security rules (MUST)
- Session tokens only in Keychain (library default). No tokens in UserDefaults, logs, analytics or Sentry breadcrumbs.
- ATS on (HTTPS only; `NSAllowsLocalNetworking` only in Debug).
- Screenshots allowed (users share). Do not add jailbreak detection.
- Copy-paste of invite code allowed; clear pasteboard reads: don't read the pasteboard automatically (use `PasteButton`/explicit paste to avoid the iOS paste banner).
- Sentry: `sendDefaultPii = false`, strip user email/IP, `beforeSend` removes request bodies and any `display_name`.
- Proof photos: process in memory/temp dir; delete temp files after upload; do not save partner photos to the camera roll automatically.

## 4. Privacy (App Store + GDPR/CCPA)

**Data collected and why**
| Data | Purpose | Linked to user | Shared with |
|---|---|---|---|
| Email (OTP) / Apple relay email | account | yes | Supabase (processor) |
| Display name, avatar color, timezone | product | yes | partner (name, color); Supabase |
| Goals, check-ins, notes | product | yes | partner; Supabase |
| Proof photos | product | yes | partner only; Supabase Storage |
| Device push token | notifications | yes | Supabase, Apple APNs |
| Purchase state | entitlements | yes | RevenueCat, Apple |
| Product analytics (events, device/OS, app version) | improve app | yes (uid) | PostHog |
| Crash diagnostics | stability | no/pseudonymous | Sentry |

- **No tracking** across apps/sites: `NSPrivacyTracking = false`, no ATT prompt, no ad SDKs.
- **`PrivacyInfo.xcprivacy`** (app + widget): declare collected data types (Email, Name, Photos/Videos, User ID, Product Interaction, Crash Data, Purchase History) as *linked, not used for tracking*; declare required-reason APIs actually used (UserDefaults `CA92.1`; file timestamp `C617.1` if used; disk space/boot time only if SDKs require — verify with Xcode's privacy report and the SDKs' own manifests). Record the verification in `docs/DECISIONS.md`.
- **User rights:** in-app *Export my data* (05 §4.4) and *Delete account* (05 §4.3, Apple Guideline 5.1.1(v)). Deletion is immediate for primary data; backups ≤ 30 days.
- **Policies** (human supplies URLs, see 10): Privacy Policy and Terms of Use linked in Sign-in, Settings, Paywall. Terms state: minimum age 16; no objectionable content; photos are shared with your partner; we may remove content/accounts for abuse; contact email for reports; response target 24 h.
- **UGC (Guideline 1.2):** report button on partner photos, ability to end/archive the couple (acts as block), published contact info, terms prohibiting abuse. These are implemented in 04 §5 and §6.
- **Region:** choose Supabase region closest to the primary audience (human decision; EU users → consider EU region + DPA). Sign DPAs with Supabase, RevenueCat, PostHog, Sentry (human task).
- **Children:** not directed to children; minimum age 16 stated; no age gate beyond Terms in MVP (Apple age rating set via questionnaire by human).

## 5. App Review checklist (verify before TestFlight external)
- [ ] Sign in with Apple works; email OTP works; reviewer demo account documented (human creates one couple fixture + notes in App Review info).
- [ ] Account deletion reachable in ≤ 3 taps from Settings.
- [ ] Paywall shows price, period, trial terms, restore, Terms/Privacy.
- [ ] Notification permission asked in context only.
- [ ] Camera usage string present; app functions if camera denied (photo picker).
- [ ] No references to other platforms or "beta" in UI. No private APIs.
- [ ] In-app content respects 1.2 UGC.
- [ ] Age rating questionnaire answered consistently with UGC (photos between two users).

## 6. Security tests (required)
- pgTAP: cross-couple reads return zero rows for every table; direct `insert/update/delete` on game tables fails; `can_view_since` hides pre-join rows; storage policies deny foreign paths (use `storage.objects` inserts with `set local role authenticated` + `request.jwt.claims`).
- Deno: webhook rejects wrong auth header; `dispatch-push` rejects missing/incorrect bearer.
- Swift: `ImageProcessor` strips GPS; logger never receives tokens (unit test redaction helper).
