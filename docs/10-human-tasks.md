# 10 — Human Tasks, Credentials, External Setup

Claude Code cannot do these. **Never block on them**: build against placeholders/mocks, keep them behind `AppConfig`, and list in `DECISIONS.md` what is stubbed. When a task below is done, the human puts values in `.env` / `ios/Config/Secrets.xcconfig` (both git-ignored).

## 1. Accounts to create (human)
| # | Task | Needed by | Notes |
|---|---|---|---|
| H1 | Apple Developer Program membership (99 USD/yr) | M5 on device, M9, M11 | Enroll as individual or organization |
| H2 | Pick final **app name**, bundle id (`com.<you>.<app>`), invite domain | M0 | Update `project.yml` (`bundleIdPrefix`, `PRODUCT_BUNDLE_IDENTIFIER`, app group id), `AppConfig`, entitlements |
| H3 | Create App ID with capabilities: Sign in with Apple, Push Notifications, App Groups (`group.<bundle id>`), Associated Domains | M5 | Same for the widget bundle id (App Groups) |
| H4 | Create **APNs auth key** (.p8) → note Key ID + Team ID | M3 test, M9 | Used by `dispatch-push` |
| H5 | Create **Sign in with Apple** key (.p8) + Services ID (for token revocation) | before M9 | **Required**: delete-account must revoke the Apple token (App Review 5.1.1(v)); also add "confirm with Apple" to the delete screen (04) and an error string (11) |
| H6 | Supabase: create **two projects** (staging, production); choose region; enable Email provider (OTP, 6 digits, 10-min expiry, custom template) and Apple provider (bundle id as client id); enable `pg_cron`, `pg_net`; set Auth rate limits | M1 (local needs only Docker) | Local dev needs no account: `supabase start` |
| H7 | RevenueCat: project, iOS app, API key (public), webhook URL + Authorization header value, entitlement `plus`, offering `default` | M11 | |
| H8 | App Store Connect: app record, **subscription group** "Hatchling Plus", products `plus_monthly` (7.99) and `plus_yearly` (49.99 + 7-day free trial), localized names, review screenshot | M11 | Sandbox testers |
| H9 | PostHog project (US or EU cloud) → project API key + host | M12 | |
| H10 | Sentry project (iOS) → DSN | M12 | |
| H11 | Domain + static hosting for `web/` (Cloudflare Pages / Netlify / GitHub Pages) serving `/i/*` landing and `/.well-known/apple-app-site-association` (JSON below, `application/json`, no redirect) | M5 for universal links; custom scheme works without it | |
| H12 | Privacy Policy URL, Terms URL, support email | M5 (placeholders OK), submission | Put into `app_config.key='links'` and `AppConfig` |
| H13 | Art: app icon (1024), creature art direction (optional), launch screen. Until then use the SwiftUI blob renderer and a placeholder icon | M12 | |
| H14 | Legal/accounting review (privacy policy, terms, tax setup, Apple banking & tax forms, Small Business Program enrollment) | Release | |
| H15 | App Store listing: screenshots, description, keywords, age rating questionnaire, App Privacy answers (derive from 08 §4), demo account for review | Release | |

## 2. Secrets & config values

`.env` (backend; used by Edge Functions via `supabase secrets set` and by scripts). Template `.env.example`:
```
# --- Supabase (per environment) ---
SUPABASE_URL=
SUPABASE_ANON_KEY=
SUPABASE_SERVICE_ROLE_KEY=
SUPABASE_PROJECT_REF=
# --- APNs ---
APNS_KEY_ID=
APNS_TEAM_ID=
APNS_BUNDLE_ID=
APNS_PRIVATE_KEY=              # contents of the .p8 (use \n for newlines)
# --- RevenueCat ---
REVENUECAT_WEBHOOK_AUTH=       # random 32+ chars; same value configured in RevenueCat
# --- Sign in with Apple token revocation (optional) ---
APPLE_CLIENT_ID=
APPLE_TEAM_ID=
APPLE_KEY_ID=
APPLE_PRIVATE_KEY=
# --- Misc ---
INVITE_DOMAIN=
```
`ios/Config/Secrets.xcconfig` (client; template `Secrets.xcconfig.example`):
```
SUPABASE_URL = https:/$()/YOUR-REF.supabase.co
SUPABASE_ANON_KEY = 
REVENUECAT_API_KEY = 
POSTHOG_API_KEY = 
POSTHOG_HOST = https:/$()/us.i.posthog.com
SENTRY_DSN = 
INVITE_DOMAIN = example.com
```
The anon key is not secret but still keep it out of git for easy environment switching. The **service role key must never appear in the iOS project.**

## 3. `apple-app-site-association` (host at `https://<INVITE_DOMAIN>/.well-known/apple-app-site-association`)
```json
{
  "applinks": {
    "details": [
      { "appIDs": ["<TEAM_ID>.<BUNDLE_ID>"], "components": [ { "/": "/i/*" } ] }
    ]
  }
}
```
`web/i/index.html` (Claude Code writes it): reads the code from the path, shows "Open in {app}" (`hatchling://invite/{code}`), the App Store button (URL set by human), and the code in plain text for manual entry.

## 4. Local development prerequisites (macOS)
Xcode (latest stable), Docker Desktop, Homebrew packages: `xcodegen swiftlint swift-format supabase/tap/supabase deno`. Node is not required.

## 5. What Claude Code should do when blocked
- Missing credential → implement against the interface, add a mock/`#if DEBUG` stub, add a visible line in `README.md` under "Needs human setup", continue.
- Ambiguous product decision → decide per 00 §2, log in `DECISIONS.md`.
- Anything that would require spending money or contacting third parties → stop and list it for the human.

## 6. First-run checklist for the human (after M0)
1. Install prerequisites (§4). 2. Start Docker. 3. `scripts/bootstrap.sh`. 4. `supabase start` → copy URL + anon key into `Secrets.xcconfig`. 5. `xcodegen generate && open Hatchling.xcodeproj`. 6. Run on simulator. 7. Work through H2–H3 before running on a real device; H4/H6 before push testing; H7/H8 before purchase testing.
