# 06 — Widgets & Notifications

## 1. Widgets (WidgetKit, `HatchlingWidgets` extension)

### 1.1 Data flow
The widget never calls the network. The app writes a **snapshot** and the widget renders it.

- `WidgetSnapshot` (Codable, in `ios/Shared/`):
```swift
struct WidgetSnapshot: Codable, Equatable {
  var version: Int = 1
  var updatedAt: Date
  var localDay: String            // "yyyy-MM-dd" in the user's tz when written
  var timeZoneID: String
  var couplePresent: Bool
  var hasPlus: Bool
  var creature: Creature?
  var streak: Int
  var me: Person
  var partner: Person?
  var goals: [GoalRow]            // max 3, shared first
  struct Creature: Codable, Equatable { var name: String?; var stage: Int; var mood: String; var state: String; var xpFraction: Double }
  struct Person: Codable, Equatable { var name: String; var done: Bool; var colorIndex: Int }
  struct GoalRow: Codable, Equatable { var emoji: String; var title: String; var meDone: Bool; var partnerDone: Bool }
}
```
- `SnapshotStore` reads/writes `snapshot.json` in the App Group container (`FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:)`) using atomic writes. Corrupt/missing file → `nil` → widget shows the **empty state**.
- `HomeStore` writes the snapshot after every successful `get_home_state`, then calls `WidgetCenter.shared.reloadAllTimelines()`.
- Snapshot contains **no** photos, emails, or partner timezone. Names are display names only.

### 1.2 Widgets
| Kind id | Families | Plan | Content |
|---|---|---|---|
| `HatchlingSmall` | `.systemSmall` | **Free** | Creature (mood-aware), streak chip, two status dots (me/partner) |
| `HatchlingMedium` | `.systemMedium` | **Plus** | Creature left; right: up to 3 goal rows with ✓ for me and partner |
| `HatchlingLock` | `.accessoryCircular`, `.accessoryRectangular`, `.accessoryInline` | **Plus** | Circular: streak count ring; Rectangular: "{creature} · You ✓ · {Partner} –"; Inline: "🔥 4 · Mochi is waiting" |

Locked (Free) state for Plus widgets: soft creature silhouette + "Unlock with Plus"; tap → `hatchling://paywall`. Gate on `snapshot.hasPlus`.

### 1.3 Timeline & freshness
- Provider returns **one entry** for `Date()` with `isStale = snapshot.localDay != todayLocalDay(device tz)`; plus a **second entry at the next local midnight** (`isStale = true`, creature neutral, text "New day — open the app"). `policy: .after(Date().addingTimeInterval(30*60))`.
- Stale state: show creature in `happy`, hide status dots, label "Open to update".
- Reload triggers: app foreground, after any successful check-in, silent push `refresh` (06 §2.4), `BGAppRefreshTask` (§1.5).

### 1.4 Rendering
- Reuse `BlobCreatureRenderer` (source folder `ios/DesignSystem/Creature` is included in BOTH targets in `project.yml` — update the widget target `sources` accordingly) in a static (non-animated) mode. Widgets use `containerBackground(for: .widget)` with brand surface color; support Dark Mode and `widgetRenderingMode` (`.accented` → tint creature with `widgetAccentable()`).
- Tap anywhere → `widgetURL(URL(string: "hatchling://home"))`.
- Add widget previews (`#Preview(as: .systemSmall)`) with fixtures: egg, happy, waiting, celebrating, sleepy, no couple, stale.

### 1.5 Background refresh
Register `BGAppRefreshTask` id `$(PRODUCT_BUNDLE_IDENTIFIER).refresh` (`BGTaskSchedulerPermittedIdentifiers` in Info.plist, `UIBackgroundModes` += `fetch`). Handler: fetch `get_home_state`, write snapshot, reload timelines, reschedule (`earliestBeginDate = now + 30 min`). iOS may delay arbitrarily; do not promise freshness in UI copy.

### 1.6 Out of scope (P1)
Interactive buttons (AppIntents), partner photo thumbnail, Live Activities, StandBy tuning.

---

## 2. Notifications (APNs)

### 2.1 Permission & registration
- Ask only at the Notifications priming screen (04 §1.6) or later from Settings. Never ask on first launch.
- On `didRegisterForRemoteNotificationsWithDeviceToken`: hex-encode, upsert `device_tokens(token, user_id, platform='ios', environment, last_seen_at=now())`. `environment = #if DEBUG "sandbox" #else "production" #endif`. Re-register on each launch (token can change).
- On sign out: delete this device's token row.

### 2.2 Types (server-generated; copy in `11-copy-and-design.md`)
| `type` | Class | Recipient | Trigger | Deep link | collapse-id |
|---|---|---|---|---|---|
| `nudge` | engagement | partner | `send_nudge` | `hatchling://home` | `nudge:{goal_id}` |
| `partner_checked_in` | engagement | partner | first check-in of the day (GR-084) | `hatchling://home` | `partner:{local_day}` |
| `morning_reminder` | engagement | self | cron (GR-085) | `hatchling://home` | `morning:{local_day}` |
| `hatched` | milestone | both | stage 0→1 | `hatchling://evolution/hatched` | `hatched` |
| `evolved` | milestone | both | stage up | `hatchling://evolution/{stage}` | `evolved:{stage}` |
| `rescue_available` | milestone | member who checked in | day → partial_rescuable | `hatchling://home` (opens Cover sheet) | `rescue:{day}` |
| `partner_joined` | milestone | owner | accept_invite | `hatchling://home` | `joined` |
| `fell_asleep` | milestone | both | GR-050 | `hatchling://home` | `asleep` |
| `refresh` (silent) | system | partner | any check-in | – | – |

Rules GR-080…GR-086 in `03-game-rules.md` are authoritative (cap = 2 engagement/day, quiet hours 22:00–07:00 recipient-local, opt-outs).

### 2.3 Payload contract
```json
{
  "aps": {"alert": {"title": "…", "body": "…"}, "sound": "default", "thread-id": "couple", "mutable-content": 1},
  "hatchling": {"type": "nudge", "deeplink": "hatchling://home", "sticker": "hug", "goal_id": "uuid"}
}
```
Client decoding is tolerant: unknown `type` → open Home. No personal data beyond display names and sticker keys.

### 2.4 Silent refresh push
`content-available: 1`, no alert; payload `{"hatchling":{"type":"refresh"}}`. `AppDelegate.application(_:didReceiveRemoteNotification:fetchCompletionHandler:)` → `HomeStore.refresh()` → write snapshot → `WidgetCenter.reloadAllTimelines()` → `completionHandler(.newData/.noData/.failed)`. Best effort only (iOS throttles).

### 2.5 Foreground presentation
`UNUserNotificationCenterDelegate.willPresent`: show banner+sound for `nudge`, `hatched`, `evolved`, `rescue_available`, `fell_asleep`; **suppress** `partner_checked_in` and `morning_reminder` when the app is active (realtime already updates UI). `didReceive`: parse `deeplink` and route via `DeepLinkRouter`.

### 2.6 Settings interplay
- iOS Settings disabled → show a small banner in Us → Notifications with `Open Settings`.
- App toggles (morning, partner) are server-side preferences in `profiles`; changing them updates the row immediately.

### 2.7 Testing
- Deno unit tests for payload builder and APNs JWT caching.
- Manual: `scripts/send-test-push.sh <device-token>` (create it) using the same `_shared/apns.ts` code path against the sandbox.
- Simulator: drag-and-drop `.apns` files with the same payload for UI routing tests (document in README).
