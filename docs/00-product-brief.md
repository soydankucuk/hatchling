# 00 — Product Brief

**Working name:** Hatchling (code name; final name is a config value).
**One-liner:** A shared pet for two people. You each complete small daily goals; together they grow one creature that becomes your couple's story.

## 1. Who and why
- **Primary users:** couples, especially long-distance couples (LDR), 18–30, English-speaking markets first (US, UK, CA, AU). Secondary: best friends ("besties") — same 2-person model, same code path (no friend-specific features in MVP).
- **Problem:** Couples want to feel close through tiny daily acts, but generic habit apps are solo, couple-content apps are conversation-only, and widget apps are decoration.
- **Why they open it on day 90:** the creature + the accumulating Memory timeline. Leaving means leaving 90 days of shared moments behind (see report §Tutundurma; implemented via Memory tab and milestones).

## 2. Product principles (decide ties with these)
1. **No guilt.** The creature never dies, shrinks or loses XP. Missing days → it sleeps; one shared action wakes it. Streak cover is a *gift* from the partner who showed up.
2. **Works alone, better together.** Every feature works with one person; the partner adds speed (XP) and meaning.
3. **Effort should count.** Verified (photo) actions earn more than self-reported taps. XP is capped per day so tapping can't be farmed.
4. **Nudges, not nagging.** At most 2 engagement pushes per day. A nudge is a sticker, never the words "you forgot".
5. **Privacy as a feature.** Photos are private to the two partners, stripped of metadata, deletable. No ads, no ad-tech SDKs, no tracking prompt.
6. **Small and cute.** Soft, rounded, warm. Fast to use (Home → check in ≤ 2 taps).

## 3. Glossary (use these exact terms in code, DB and UI)
| Term | Meaning |
|---|---|
| **Couple** | The unit of two users sharing one creature. DB table `couples`. In UI say "us"/"your partner", never "couple" as a label of identity. |
| **Partner** | The other member of a couple. |
| **Creature** | The shared pet; species `blobby` in MVP. Stages: Egg(0), Hatchling(1), Pup(2), Buddy(3), Guardian(4, Plus). |
| **Goal** | A recurring daily intention. `shared` (both do it) or `personal` (one does it). |
| **Check-in** | One user's completion of one goal on one local day. Honor (tap) or Proof (photo). |
| **Couple day** | A calendar date `D` that is complete when both members each checked in on their own local `D`. |
| **Streak** | Consecutive complete/covered couple days. |
| **Cover token** | A monthly gift (2 per member) to rescue a day your partner missed. |
| **Nudge** | A sticker sent to a partner about a specific incomplete goal. |
| **Memory** | The timeline of proof photos and milestone events ("Our story"). |
| **Break** | Pause mode: no missed days accrue. |
| **Plus** | The paid subscription ("Hatchling Plus"). One subscription unlocks both partners. |

## 4. MVP scope (Phase 1, ~8 weeks of build, iOS only)

IDs are used in the build plan and tests.

| ID | Feature | In MVP |
|---|---|---|
| F-001 | Sign in with Apple + email OTP | ✅ |
| F-002 | Profile (name, avatar color), auto timezone | ✅ |
| F-003 | Create couple/egg, invite by link/code, accept, solo start | ✅ |
| F-004 | Goals: templates, custom, shared/personal, schedule, honor/proof, limits | ✅ |
| F-005 | Check-in: honor (5 s undo), proof photo (camera/library), notes | ✅ |
| F-006 | XP, stages, hatch/evolve celebration, naming | ✅ |
| F-007 | Streak, couple days, cover tokens, sleepy creature | ✅ |
| F-008 | Nudges (5 stickers) | ✅ |
| F-009 | Push notifications (APNs), cap, quiet hours | ✅ |
| F-010 | Widgets: small (free); medium + lock screen (Plus) | ✅ |
| F-011 | Memory timeline | ✅ |
| F-012 | Break mode, archive couple, past couples | ✅ |
| F-013 | Plus subscription (RevenueCat), gating, restore | ✅ |
| F-014 | Settings, export data, delete account | ✅ |
| F-015 | Analytics, crash reporting, remote game config | ✅ |
| F-016 | Share card on evolution | ✅ |

**Explicitly out of MVP (do NOT build, do not stub UI for):** HealthKit auto-verification, Screen Time/Family Controls co-focus, Live Activities, seasons, Year-in-review, cosmetic shop, ads, Android, iPad layout, friends mode UI (besties are the same model but not marketed), voice-note nudges, web app, interactive widget buttons, multiple creature species, in-app chat, partner photo reactions, Apple Watch, localization beyond English, Rive animations (use the SwiftUI blob renderer; keep `CreatureRenderer` protocol so Rive can replace it).

## 5. Success metrics (instrumented from day 1; see 07 §3)
- Invite acceptance within 48 h ≥ 50 %
- Couple activation (both check in on activation day) ≥ 40 %
- Couple W4 retention ≥ 25 %
- Trial start ≥ 8 % of active couples; trial→paid ≥ 40 %
These are starting hypotheses, not benchmarks.

## 6. Constraints
- Solo developer + Claude Code. Prefer boring, well-documented tech. Every feature must be testable on simulator + local Supabase.
- English UI only; code, comments, commit messages in English.
- Minimum age 16 (Terms). App Store age rating set by the human via questionnaire.
- Budget-conscious: Supabase free/pro tier sufficient for ≤ 20k couples; no per-user paid third-party services beyond RevenueCat/PostHog/Sentry free tiers.
