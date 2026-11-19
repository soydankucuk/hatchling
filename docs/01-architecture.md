# 01 — Architecture, Stack, Repo Layout

## 1. Stack (decided; do not substitute without writing a note in `docs/DECISIONS.md`)

| Concern | Choice | Notes |
|---|---|---|
| Platform | **iOS 17.0+ only** (iPhone; iPad runs as scaled iPhone app, no iPad layout) | Needed for `@Observable`, interactive widgets, modern WidgetKit |
| Language / UI | Swift (Swift 5 language mode, `SWIFT_STRICT_CONCURRENCY=complete`), **SwiftUI** | No UIKit except thin wrappers (camera, share sheet) |
| Project generation | **XcodeGen** (`project.yml`) | `.xcodeproj` is git-ignored and always generated; lets Claude Code manage targets without Xcode GUI |
| Dependencies | Swift Package Manager | supabase-swift, RevenueCat (purchases-ios), PostHog iOS, Sentry Cocoa. Add Rive later (post-MVP). |
| Backend | **Supabase**: Postgres, Auth, Storage, Realtime, Edge Functions (Deno/TS), pg_cron, pg_net | Local dev via `supabase start` |
| Auth | Sign in with Apple (native, `signInWithIdToken`) + Email OTP (6-digit code) | No passwords |
| Push | Direct **APNs** (token-based `.p8`) from an Edge Function using an outbox table | No Firebase |
| Subscriptions | **RevenueCat** (webhook → `user_entitlements`) | Entitlement id `plus` |
| Analytics | **PostHog** (events + groups) | No ad SDKs, no ATT prompt |
| Crash reporting | **Sentry** | PII scrubbing on |
| CI (optional, M13) | GitHub Actions: xcodegen + build + test on macOS; `supabase test db` on Ubuntu | |
| Lint/format | SwiftLint + swift-format (config files in repo root) | Run before each commit |

Working app name: **Hatchling** (code name). Display name, bundle id and domain are config values — never hard-code the string "Hatchling" in UI; use `AppConfig.displayName` (reads `CFBundleDisplayName`).

## 2. Repo layout (create exactly this)

```
hatchling/
├─ CLAUDE.md                     # instructions for you (already present)
├─ README.md                     # how to run everything (you write in M0)
├─ project.yml                   # XcodeGen spec (§4)
├─ .env.example                  # backend secrets template (never commit .env)
├─ .gitignore                    # *.xcodeproj, .env, Secrets.xcconfig, .build, DerivedData, supabase/.branches, supabase/.temp
├─ .swiftlint.yml  /  .swift-format
├─ docs/                         # specs (this folder). DECISIONS.md is yours to maintain.
├─ ios/
│  ├─ App/                       # HatchlingApp.swift, AppDelegate.swift, RootView.swift, DeepLinkRouter.swift
│  ├─ Config/                    # Base.xcconfig, Debug.xcconfig, Release.xcconfig, Secrets.xcconfig.example
│  ├─ Core/
│  │   ├─ Models/                # Codable DTOs mirroring JSON in 05 (HomeState, Goal, Creature, …)
│  │   ├─ Errors/                # AppError, ServerErrorCode
│  │   ├─ Logging/               # Log.swift (os.Logger wrappers)
│  │   └─ Utilities/             # Date helpers, ImageProcessor, Debouncer, Clock protocol
│  ├─ Backend/
│  │   ├─ BackendClient.swift    # protocol + LiveBackendClient (supabase-swift)
│  │   ├─ MockBackendClient.swift
│  │   ├─ OfflineQueue/          # CheckinQueue.swift
│  │   └─ Realtime/              # CoupleRealtime.swift
│  ├─ DesignSystem/
│  │   ├─ Tokens/                # Colors, Typography, Spacing, Radius, Motion
│  │   ├─ Components/            # PrimaryButton, Card, ProgressBar, Chip, AvatarDot, Toast, EmptyState, …
│  │   └─ Creature/              # CreatureView.swift, CreatureRenderer (protocol), BlobCreatureRenderer.swift
│  ├─ Features/
│  │   ├─ Onboarding/  Home/  Goals/  Checkin/  Nudge/  Memory/  Settings/  Paywall/  Evolution/
│  │   └─ (each: *View.swift, *ViewModel.swift, *Tests in Tests/)
│  ├─ Services/                  # AuthService, PushService, EntitlementService, AnalyticsService, NotificationScheduler
│  ├─ Shared/                    # compiled into app AND widget: WidgetSnapshot.swift, SnapshotStore.swift, CreatureMini.swift
│  ├─ Widgets/                   # HatchlingWidgets.swift, Provider.swift, SmallView.swift, MediumView.swift, LockScreenViews.swift
│  ├─ Resources/                 # Assets.xcassets, Localizable.xcstrings, GoalTemplates.json, PrivacyInfo.xcprivacy
│  └─ Tests/
│      ├─ HatchlingTests/        # unit tests (view models, queue, image processor, date logic)
│      └─ HatchlingUITests/      # onboarding smoke test with -UITest mock backend
├─ supabase/
│  ├─ config.toml
│  ├─ migrations/                # provided: init + RLS. You add: functions, cron.
│  ├─ functions/                 # dispatch-push/, revenuecat-webhook/, delete-account/, export-data/, _shared/
│  ├─ tests/                     # pgTAP (see 03 §10)
│  └─ seed.sql                   # local dev data only
└─ web/                          # static invite landing page + apple-app-site-association (served by human-chosen host)
```

## 3. iOS app architecture

### 3.1 Layers
`View (SwiftUI)` → `ViewModel (@Observable, @MainActor)` → `Service/Repository protocol` → `BackendClient (supabase-swift)`.
- Views contain no networking and no business rules.
- ViewModels hold UI state, call services, map `AppError` → user copy. They are unit-tested with `MockBackendClient`.
- **`AppEnvironment`** (struct of protocol values) is injected through SwiftUI `@Environment`. Provide `.live`, `.mock`, `.preview`.
- Launch argument `-UITest` selects `.mock` (deterministic fixtures from `Backend/MockBackendClient.swift`).

### 3.2 Stores (app-wide, `@Observable`, created in `HatchlingApp`)
- `SessionStore` — auth state machine: `loading → signedOut → needsProfile → needsCouple → ready`. Drives `RootView`.
- `HomeStore` — owns the latest `HomeState`, `refresh()`, optimistic updates for check-ins, realtime subscription, widget snapshot writing.
- `EntitlementStore` — RevenueCat `CustomerInfo` + server `has_plus` (couple-level). `hasPlus` = either.
- `ToastCenter` — queue for transient messages (undo toast lives here).

### 3.3 Navigation
`TabView` with 4 tabs: **Home**, **Goals**, **Memory**, **Us**. Each tab has its own `NavigationStack` with typed `navigationDestination`. Sheets/fullScreenCovers: Check-in, Nudge, Cover, Paywall, Evolution, NameCreature. Deep links (`DeepLinkRouter`): `hatchling://home`, `hatchling://invite/{code}`, `hatchling://paywall`, `hatchling://evolution/hatched`, `hatchling://evolution/{stage}`, and universal link `https://{INVITE_DOMAIN}/i/{code}`. Unknown paths open Home.

### 3.4 Offline strategy
- Online-first. `HomeStore` persists the last `HomeState` JSON to disk and shows it with an "Offline — showing last update" banner when requests fail.
- **Check-ins are queued.** `CheckinQueue` persists pending check-ins (`id` = client UUID, goal id, verification, note, proof local file URL, enqueue time, `for_yesterday`) in Application Support. It flushes on app foreground, network regain (`NWPathMonitor`), and after each enqueue. Retry with exponential backoff (2 s, 4 s … max 5 min). Non-retryable server errors (`ERR_VALIDATION`, `ERR_GOAL_NOT_FOUND`, `ERR_GOAL_NOT_SCHEDULED`, `ERR_ALREADY_CHECKED_IN`, `ERR_LATE_WINDOW_CLOSED`) drop the item and show a toast. Because the server is idempotent on `checkin_id`, retries are safe.
- Proof photos upload to Storage FIRST (path `{couple_id}/{user_id}/{checkin_id}.jpg`, `upsert=false`; a 409/Duplicate response counts as success because the path contains the `checkin_id`, so the same name is always the same photo), then call `submit_checkin`. Both steps are inside one queue item; the upload step is skipped if already done. Storage has no UPDATE policy on purpose (a shared photo must not be replaced).

### 3.5 Realtime
`CoupleRealtime` subscribes when the app is active and a couple exists (see 05 §5). Debounced re-fetch of `get_home_state`. Unsubscribes on `scenePhase != .active`.

### 3.6 Images
`ImageProcessor.prepareProof(_ image: UIImage) -> Data`: downscale so the longest edge ≤ 1280 px, re-encode as JPEG from a fresh `CGImage` (this **drops all EXIF/GPS metadata**), quality 0.7, then reduce quality in 0.1 steps (min 0.4) until ≤ 900 KB. Unit-test that GPS metadata is absent.

### 3.7 Concurrency & errors
- `@MainActor` view models; services are `Sendable` actors/structs. No `DispatchQueue.main.async` in new code.
- `AppError` cases: `.server(ServerErrorCode)`, `.offline`, `.unauthenticated`, `.cancelled`, `.unknown(String)`. `ServerErrorCode` is an enum with raw values equal to the `ERR_*` strings in 05 §0 and an `.other(String)` fallback.
- Logging via `Log.<category>.info/error` (`os.Logger`). Never log tokens, emails, photo paths, or display names.

### 3.8 Localization
All user-visible strings via `String(localized:)` / `Text("key")` with keys in `Localizable.xcstrings`. Source language English. Provide only `en` in MVP but never concatenate sentences; use format specifiers and `stringsdict`-style plural variations in the catalog. Dates/numbers via `FormatStyle`.

### 3.9 Accessibility
Dynamic Type up to `.accessibility3` without clipping; VoiceOver labels for every control, creature (`"Mochi, a happy Buddy, level 3"`), widgets; ≥ 44×44 pt hit targets; `Reduce Motion` replaces animations with fades; contrast ≥ 4.5:1 for text.

## 4. `project.yml` (XcodeGen) — starting point

```yaml
name: Hatchling
options:
  bundleIdPrefix: com.example            # HUMAN: replace (see 10-human-tasks)
  deploymentTarget: { iOS: "17.0" }
  createIntermediateGroups: true
  developmentLanguage: en
configFiles:
  Debug: ios/Config/Debug.xcconfig
  Release: ios/Config/Release.xcconfig
settings:
  base:
    SWIFT_VERSION: "5.0"
    SWIFT_STRICT_CONCURRENCY: complete
    ENABLE_USER_SCRIPT_SANDBOXING: YES
    MARKETING_VERSION: "0.1.0"
    CURRENT_PROJECT_VERSION: "1"
packages:
  Supabase:   { url: "https://github.com/supabase/supabase-swift", from: "2.0.0" }
  RevenueCat: { url: "https://github.com/RevenueCat/purchases-ios-spm", from: "5.0.0" }
  PostHog:    { url: "https://github.com/PostHog/posthog-ios", from: "3.0.0" }
  Sentry:     { url: "https://github.com/getsentry/sentry-cocoa", from: "8.0.0" }
targets:
  Hatchling:
    type: application
    platform: iOS
    sources:
      - { path: ios/App }
      - { path: ios/Core }
      - { path: ios/Backend }
      - { path: ios/DesignSystem }
      - { path: ios/Features }
      - { path: ios/Services }
      - { path: ios/Shared }
      - { path: ios/Resources }
    dependencies:
      - package: Supabase
        product: Supabase
      - package: RevenueCat
        product: RevenueCat
      - package: RevenueCat
        product: RevenueCatUI
      - package: PostHog
        product: PostHog
      - package: Sentry
        product: Sentry
      - target: HatchlingWidgets
        embed: true
    entitlements:
      path: ios/App/Hatchling.entitlements
      properties:
        aps-environment: development
        com.apple.developer.applesignin: [Default]
        com.apple.security.application-groups: [group.$(PRODUCT_BUNDLE_IDENTIFIER)]
        com.apple.developer.associated-domains: ["applinks:$(INVITE_DOMAIN)"]
    info:
      path: ios/App/Info.plist
      properties:
        CFBundleDisplayName: Hatchling
        UILaunchScreen: {}
        UISupportedInterfaceOrientations: [UIInterfaceOrientationPortrait]
        UIBackgroundModes: [remote-notification]
        ITSAppUsesNonExemptEncryption: false
        NSCameraUsageDescription: "Take a photo to share as proof with your partner."
        CFBundleURLTypes:
          - CFBundleURLSchemes: [hatchling]
        # Values below come from xcconfig (see §5):
        SUPABASE_URL: $(SUPABASE_URL)
        SUPABASE_ANON_KEY: $(SUPABASE_ANON_KEY)
        REVENUECAT_API_KEY: $(REVENUECAT_API_KEY)
        POSTHOG_API_KEY: $(POSTHOG_API_KEY)
        POSTHOG_HOST: $(POSTHOG_HOST)
        SENTRY_DSN: $(SENTRY_DSN)
        INVITE_DOMAIN: $(INVITE_DOMAIN)
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.example.hatchling
        ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon
  HatchlingWidgets:
    type: app-extension
    platform: iOS
    sources:
      - { path: ios/Widgets }
      - { path: ios/Shared }
      - { path: ios/DesignSystem/Tokens }
      - { path: ios/DesignSystem/Creature }
    entitlements:
      path: ios/Widgets/HatchlingWidgets.entitlements
      properties:
        com.apple.security.application-groups: [group.com.example.hatchling]
    info:
      path: ios/Widgets/Info.plist
      properties:
        CFBundleDisplayName: Hatchling
        NSExtension:
          NSExtensionPointIdentifier: com.apple.widgetkit-extension
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.example.hatchling.widgets
  HatchlingTests:
    type: bundle.unit-test
    platform: iOS
    sources: [{ path: ios/Tests/HatchlingTests }]
    dependencies: [{ target: Hatchling }]
  HatchlingUITests:
    type: bundle.ui-testing
    platform: iOS
    sources: [{ path: ios/Tests/HatchlingUITests }]
    dependencies: [{ target: Hatchling }]
schemes:
  Hatchling:
    build: { targets: { Hatchling: all, HatchlingTests: [test], HatchlingUITests: [test] } }
    test: { targets: [HatchlingTests, HatchlingUITests], gatherCoverageData: true }
```
Adjust paths/groups as needed; keep the principle: app + widget extension share `ios/Shared`; the app group id is `group.<bundle id>`; widgets never import app features.

## 5. Configuration and secrets (iOS)

`ios/Config/Base.xcconfig` holds non-secret defaults. `ios/Config/Secrets.xcconfig` (git-ignored; template `Secrets.xcconfig.example`) holds keys. `Debug.xcconfig`/`Release.xcconfig` `#include` Base then `#include? "Secrets.xcconfig"`.

**xcconfig URL gotcha:** `//` starts a comment, so write URLs as `SUPABASE_URL = https:/$()/abcd.supabase.co`. Read config in Swift through one `AppConfig` struct (`Bundle.main.object(forInfoDictionaryKey:)`), failing fast with a clear `fatalError` message in DEBUG when a value is empty.

`AppConfig` exposes: `supabaseURL`, `supabaseAnonKey`, `revenueCatKey`, `postHogKey`, `postHogHost`, `sentryDSN`, `inviteDomain`, `displayName`, `appGroupID`, `isUITest`.

Debug builds default to the **local** Supabase (`http://127.0.0.1:54321`, anon key printed by `supabase status`). Remember local-network ATS: Debug Info.plist adds `NSAppTransportSecurity → NSAllowsLocalNetworking = YES`.

## 6. Backend structure

`supabase/functions/_shared/` holds `apns.ts` (JWT + HTTP/2 client), `supabaseAdmin.ts`, `cors.ts`, `types.ts`. Each function folder has `index.ts` and a Deno test file. Use `deno test` (no network) for pure logic (APNs payload building, RevenueCat event mapping). SQL tests are pgTAP (`supabase test db`).

## 7. Environments
- **local**: `supabase start`, simulator, StoreKit configuration file for IAP tests (`ios/Resources/Hatchling.storekit` with `plus_monthly`, `plus_yearly`).
- **staging**: separate Supabase project + RevenueCat sandbox, TestFlight internal builds.
- **production**: separate Supabase project.
Environment is selected by xcconfig, not code.
