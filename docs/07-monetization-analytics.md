# 07 — Monetization & Analytics

## 1. Plus (subscription)

**Model:** one subscription ("Hatchling Plus") covers **both partners** of a couple. No ads. No loot boxes. Memories are never held hostage: all data stays accessible on Free.

| Capability | Free | Plus |
|---|---|---|
| Creature stages | up to **3 (Buddy)**; XP keeps accumulating | stage **4 (Guardian)** and future species/seasons |
| Goals (per couple) | 1 shared + 1 personal per member | up to 3 shared + 3 personal per member |
| Verification | honor + photo | honor + photo (HealthKit/co-focus arrive later) |
| Widgets | small | small + medium + lock screen |
| Memory timeline | full, always saved | + export (P1), + year recap (P1) |
| Cover tokens | 2 / member / month | 2 / member / month (same) |
| Nudges | 5 stickers | 5 stickers (more packs P1) |

**Products (App Store Connect, one subscription group "Hatchling Plus"):**
| Product id | Period | Target price (USD tier) | Intro offer |
|---|---|---|---|
| `plus_monthly` | 1 month | 7.99 | none |
| `plus_yearly` | 1 year | 49.99 | 7-day free trial |
RevenueCat: entitlement id **`plus`**; offering **`default`** with packages `$rc_monthly` → `plus_monthly`, `$rc_annual` → `plus_yearly`. Prices shown in-app come from StoreKit `localizedPriceString`; "Save X%" is computed from the two packages. Test alternatives (59.99 yearly, trial on/off) later via RevenueCat Experiments — **no code change** should be needed (read offerings dynamically).

**Identity:** after sign-in call `Purchases.shared.logIn(<supabase uid string>)`; on sign out `logOut()`. This makes RevenueCat `app_user_id` = Supabase uid so the webhook can map to `user_entitlements`.

**Sharing semantics:** `couple has Plus` = any present member has an active entitlement (GR-060). The partner who didn't buy sees Plus via `get_home_state.me.has_plus` (couple-level). If the buyer deletes their account or the couple is archived, Plus ends for the other partner at the next sync; the UI states this on the paywall footnote ("Plus is tied to the account that subscribed").

**Paywall triggers** (each logged as `paywall_viewed {source}`): `goal_limit`, `stage_cap`, `widget_locked`, `settings`, `post_evolution` (shown once after the first evolution at stage 2, dismissible, never before day 3), `deeplink`. Never show a paywall during onboarding.

**Compliance copy** (Apple 3.1.2): auto-renew wording, price + period near the button, cancellation how-to, links to Terms & Privacy, restore button. Exact text in `11`.

**Local entitlement logic (`EntitlementStore`):** `hasPlus = purchases.customerInfo.entitlements["plus"]?.isActive == true || homeState.me.has_plus`. Debug-only toggle to force Plus.

**Webhook:** see 05 §4.2. Idempotent upsert; log event ids; ignore unknown users.

## 2. Analytics (PostHog)

**Principles:** no PII (no names, emails, photo paths, notes); identify with the Supabase uid; set group `couple` = couple id. Respect "Share analytics" toggle in Settings (default ON; if OFF `PostHogSDK.shared.optOut()`). No IDFA, no ATT.

**Person properties:** `app_version`, `os_version`, `locale`, `timezone`, `has_plus` (bool), `platform`.
**Group properties (couple):** `status`, `stage`, `streak_bucket` (0,1-2,3-6,7-13,14-29,30+), `days_since_activation`.

**Event catalog** (snake_case; add a Swift enum `AnalyticsEvent` so names are compile-time checked):

| Event | Properties |
|---|---|
| `app_opened` | `source` (`cold`,`push`,`widget`,`link`) |
| `onboarding_step_viewed` | `step` |
| `signed_in` | `method` (`apple`,`email`) |
| `profile_completed` | – |
| `couple_created` | – |
| `invite_shared` | `channel` |
| `invite_accepted` | `hours_since_created` |
| `goal_created` | `kind`, `verification`, `template_key?` |
| `goal_archived` | `kind` |
| `home_viewed` | `goals_total`, `goals_done_me`, `goals_done_partner` |
| `checkin_submitted` | `verification`, `kind`, `xp`, `day_complete` (bool), `queued_offline` (bool) |
| `nudge_sent` | `sticker` |
| `nudge_opened` | – |
| `cover_used` | `tokens_left` |
| `creature_hatched` | `days_since_activation` |
| `creature_evolved` | `stage`, `days_since_activation` |
| `share_card_generated` | `stage` |
| `notification_permission` | `result` (`granted`,`denied`,`skipped`), `source` |
| `paywall_viewed` | `source` |
| `paywall_plan_selected` | `package` |
| `purchase_started` / `purchase_completed` / `purchase_failed` / `purchase_restored` | `package`, `error_code?` |
| `couple_paused` / `couple_resumed` | `days` |
| `couple_archived` | `streak`, `days_since_activation` |
| `account_deleted` | – |
| `error_shown` | `code`, `screen` |
| `widget_installed_count` | `count` (sent on foreground from `WidgetCenter.getCurrentConfigurations`) |

## 3. Business metrics (SQL views, schema `analytics`, service-role only)

Create in `…0400_analytics_views.sql`. Definitions (must match the report's gates):

- **`analytics.invite_acceptance`** — per invite created: `accepted_within_48h = accepted_at <= created_at + interval '48 hours'`. KPI = share of invites (excluding expired-never-sent is impossible to know; count all) with `accepted_within_48h`.
- **`analytics.couple_activation`** — for active couples: `activation_day = (activated_at at time zone owner_tz)::date`; activated if both members have ≥ 1 check-in with `local_day = activation_day`. 
- **`analytics.couple_w4_retention`** — for couples with `activated_at <= now() - interval '28 days'`: retained if in the 7 local days ending on `activation_day + 27`, **each** member has check-ins on ≥ 3 distinct `local_day`s.
- **`analytics.daily_active_couples`** — count of couples with `couple_days.status in ('complete','covered')` per day.
- **`analytics.funnel_onboarding`** — sign-up → profile → couple created → first goal → first check-in → partner joined (from tables, not PostHog).
- **`analytics.revenue_mirror`** — count of `user_entitlements` active by product (approximate; RevenueCat dashboard is the source of truth for revenue).

Trial/paid conversion and MRR come from the RevenueCat dashboard; do not rebuild them.

## 4. Remote config
Game numbers: `app_config.game_rules` (see init migration). Fetch on launch and cache. Display-only values (XP thresholds, limits) read from `get_home_state.config`. Paywall copy/price experiments: RevenueCat. No other remote-config system.

## 5. Feature flags
Table `app_config.key='flags'` JSON, e.g. `{"paywall_after_evolution": true, "share_card": true}`. Client reads at launch; unknown flags default to `false`. Keep the list small; delete flags after launch.
