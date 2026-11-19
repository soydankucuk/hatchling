# 04 — Screens, States, Flows

Conventions
- Each screen lists: **Purpose · Data · Layout (top→bottom) · Actions · States · Analytics · A11y.**
- Copy keys (`copy.*`) refer to strings in `11-copy-and-design.md`. Never inline strings.
- States always include **loading** (skeleton, no spinner-only screens), **error** (retry), **offline** where relevant.
- Analytics event names are in `07-monetization-analytics.md` §2; properties are listed there.
- "MVP" = in scope for Phase 1. Items marked **P1** are explicitly NOT in the MVP.

---

## 0. App launch / routing (`RootView`)

`SessionStore.state`:
1. `loading` → splash (app icon on brand background, 0.4 s min).
2. `signedOut` → **Welcome** (§1).
3. `needsProfile` → **Profile setup** (§1.3).
4. `needsCouple` → **Egg setup** (§1.4).
5. `ready` → `MainTabView`.

On every launch/foreground when `ready`: `update_timezone` if device tz differs; refresh `HomeStore`; register for remote notifications if authorized; flush `CheckinQueue`.

---

## 1. Onboarding

### 1.1 Welcome (3-page pager, skippable after page 1)
- Page 1: hero creature (egg wobble) — `copy.onb.p1.title/body` ("Grow something together").
- Page 2: two phones with one creature — "Small daily goals, one creature".
- Page 3: widget preview — "Always on your home screen".
- Bottom: Page dots; primary button `Continue` (last page: `Get started`). Secondary: `I have an invite code` (stores intent flag, then continues to Sign-in).
- Analytics: `onboarding_step_viewed {step: "welcome_1|2|3"}`.

### 1.2 Sign in
- Buttons: **Sign in with Apple** (system button, `.black` style adapting to dark mode), **Continue with email**.
- Email flow: email field (validated with regex + trimming) → `Send code` → 6-digit code entry (auto-advance, paste support, `oneTimeCode` content type) → verify. Resend button disabled for 30 s with countdown.
- Legal footer: "By continuing you agree to the Terms and Privacy Policy" (links to `AppConfig` URLs; see `10-human-tasks.md`).
- Errors: user cancel is silent; other failures show `auth.generic` or `offline` (11 §5.8).
- On success: `SessionStore` loads profile; `signed_in {method}`.
- A11y: code field announces "6-digit code, digit n of 6".

### 1.3 Profile setup
- Fields: display name (1–30 chars; prefilled from Apple full name if given), avatar color picker (8 swatches).
- Footer note: "Your timezone is set automatically: {tz}." Save sets `display_name`, `avatar_color`, calls `update_timezone`, sets `onboarding_completed_at`.
- Button disabled until name valid.

### 1.4 Egg setup (`needsCouple`)
Two choices on one screen (cards):
1. **Start an egg** → `create_couple()`; navigates to **Invite** (§1.5).
2. **I have a code** → code entry (8 chars, uppercase, ambiguous letters auto-corrected: `O→0 invalid` rather than correct; the alphabet excludes `0 1 I L O`, so show validation hint). If the app was opened via an invite link, the code is prefilled and a preview card appears using `peek_invite` (inviter name) with `Join {name}` button.
- Code field rules: 8 characters, auto-uppercased, spaces/hyphens ignored; the invite alphabet excludes `0 1 I L O`, so those characters are rejected as you type with the inline hint `egg.code.invalidChars`.
- `accept_invite` success → gentle animation (no confetti); go to Notifications priming (§1.6).
- Errors map: `ERR_INVITE_INVALID`, `ERR_INVITE_OWN`, `ERR_INVITE_RATE_LIMITED`, `ERR_ALREADY_IN_COUPLE` (→ 11 §5.8).

### 1.5 Invite (owner, status `pending`)
- Big egg (wobble). Title `invite.title` ("Your egg needs a partner to hatch"). Body: "You can start without them — your egg grows slower alone."
- Code displayed in large monospaced groups (`K7MQ 2XJD`), tap to copy (toast "Copied").
- Buttons: **Share invite** (system share sheet with text `invite.shareText` and the universal link), **Copy link**, **Start on my own** (→ Notifications priming → Home).
- A pending invite also remains reachable from Home (banner "Invite {…}") and Us → Partner.
- Analytics: `couple_created`, `invite_shared {channel}` (channel from share completion activity type if available, else `unknown`).

### 1.6 Notifications priming
- Explains value ("We'll nudge you at most twice a day"). Button `Turn on notifications` → system permission → `notification_permission {result}`; `Not now` allowed. If granted: `registerForRemoteNotifications()` and upsert `device_tokens`.

### 1.7 First goals (right after priming, if the user has no goals)
- Shows template grid (see `GoalTemplates.json` in `11`) with `Shared` and `Personal` sections; user must pick **at least one** (free limit: 1 shared + 1 personal; the UI enforces and explains the limit with a lock icon → Paywall).
- Each template card: emoji, title, verification badge (✋ honor / 📷 proof), `+` button. "Create your own" opens the Goal editor (§4.2).
- `Done` → Home.

---

## 2. Home (tab 1) — MVP, most important screen

**Purpose:** see the creature, today's progress for both, and check in fast (≤ 2 taps for an honor goal).

**Data:** `HomeState` (05 §2). Realtime-refreshed. Last state cached.

**Layout (top → bottom):**
1. **Top bar:** left — streak chip `🔥 {n}` (hidden when 0; label "n-day streak"); right — avatar dots for me/partner showing today's status (filled = done). Tapping the chip opens a **Streak sheet** (current, best, next milestone, cover tokens).
2. **Creature stage:** `CreatureView` (≈ 40% of screen height), mood-driven animation (`egg`, `happy`, `waiting`, `celebrating`, `sleepy`), name below (`Name your hatchling` button if `stage>=1 && name==null`). Tap = small bounce + haptic. Speech bubble line from `copy.creature.line.{mood}` (rotating, deterministic per day).
3. **XP bar:** progress from `prev_stage_xp` to `next_stage_xp` (`87 / 200 XP`). At free cap (`stage_locked_by_plus`): bar full, label `Max level on Free` + Plus pill → Paywall.
4. **Today card:**
   - Header: "Today" + partner timezone hint when dates differ: "Sam's day starts in 3h" (when `partner.local_day < me.local_day`) or "Sam is already on tomorrow" (when ahead). Use `copy.home.partnerDay.*`.
   - **Shared goals** list then **My goals** list. Row: emoji, title, verification badge, my checkbox (large), partner status dot with avatar color. Completed rows show ✓ and XP earned (`+2`).
   - **Partner's goals** collapsible section "Sam's goals" (from `partner_goals_today`): read-only rows with a **Nudge** button (hand wave icon) on incomplete ones (disabled with tooltip if already nudged today or couple paused).
5. **Banners (stackable, max 2 visible, priority order):** pending invite; rescue ("Sam missed yesterday — cover for them? (2 tokens left)" shown to the member who checked in); partner nudge received (sticker + "Sam sent you 🤗" — dismiss marks read); offline; paused ("On a break until Dec 3 · Resume").
6. **Bottom safe area:** tab bar.

**Check-in interactions (see §3):** tapping a checkbox on an *honor* goal triggers the **delayed commit**; on a *proof* goal opens the Proof sheet.

**States:**
- Loading: skeleton creature + shimmer rows.
- Empty goals (`today.goals` empty and no partner goals): card "Add your first goal" → Goals tab.
- Error without cache: full-screen retry.
- Sleepy: dimmed palette; header line "Mochi is sleeping. Do something together to wake them." CTA scrolls to goals.
- Day complete: creature `celebrating` once (not looping), card header turns "All done today" with soft success tint.
- Paused: goals still checkable; streak chip shows pause icon.

**A11y:** each goal row is one accessibility element: "Drink water, shared goal. You: done. Sam: not yet. Double tap to mark done."

**Analytics:** `home_viewed` (once per foreground), `checkin_submitted`, `nudge_sent`, `cover_used`.

---

## 3. Check-in flows

### 3.1 Honor goal — delayed commit
1. User taps checkbox → row animates to ✓ immediately (optimistic) and a **Toast** appears: `Marked "{goal}" · Undo` for **5 s** (`undo_window_seconds`).
2. Undo within 5 s → revert row, cancel (nothing was sent).
3. After 5 s → enqueue into `CheckinQueue` (client UUID) → flush → `submit_checkin`. Result updates `HomeStore` (XP, bar, creature mood). If `evolved` or `hatched` present → **Evolution** screen (§7). If `fed` true → creature `celebrating` + soft haptic success.
4. If the app is backgrounded/killed during the 5 s window, the pending item is persisted to the queue immediately with `commitAt = now+5s` and still honors undo if the app is foregrounded before `commitAt`. (Simplest: write queue item with `state=pendingUndo`; flip to `ready` at commitAt.)

### 3.2 Proof goal — Proof sheet
- Sheet (medium/large detents): title = goal; **Camera** button (system camera) and **Choose photo** (`PhotosPicker`). After capture: preview (square crop preview only; stored uncropped but resized), optional note field (≤ 140 chars, counter), `Send to {partner}` primary, `Retake` secondary.
- On send: `ImageProcessor.prepareProof` → enqueue (upload + submit). Optimistic ✓ immediately; if the queue later fails permanently, revert with toast.
- Camera permission denied: inline message + `Open Settings`.
- No undo (photo send is explicit).
- Partner sees the photo as a thumbnail on their Home row and on Memory.

### 3.3 Nudge sheet
- Opened from a partner's incomplete goal. Shows 5 sticker buttons (emoji + label): cheer 📣, hug 🤗, you_got_this 💪, miss_you 💛, proud 🥹. Tapping sends immediately via `send_nudge`, closes with toast `Sent to {name}`; if `push_delivered=false` toast says `Sent — they'll see it in the app`.
- Error `ERR_NUDGE_LIMIT` → toast `You already nudged them about this today`.

### 3.4 Cover sheet (rescue)
- From the rescue banner. Explains: "Use 1 cover token to keep your streak alive for {day}." Shows tokens left; `Cover for {name}` primary; `Not now`.
- Success: confetti-free subtle animation, streak chip updates; event appears in Memory.

---

## 4. Goals (tab 2) — MVP

### 4.1 Goals list
- Segmented control: **Shared** | **Mine** | **{Partner}'s** (read-only).
- List rows: emoji, title, schedule summary ("Every day" / "Mon, Wed, Fri"), verification badge, drag handle (reorder, only for own/shared), swipe actions: Archive.
- Footer: counter `1/1 shared · 1/1 personal` with `Get more with Plus` link when at limit.
- `+` button (nav bar): opens **Goal editor** or paywall if limit reached.
- Empty state: illustration + "Pick a goal to start growing".

### 4.2 Goal editor (sheet)
- Fields: kind (Shared/Personal — locked after creation), emoji (picker with 24 curated emojis + system emoji keyboard), title (≤ 60), schedule (7 day chips, default all), verification (Honor | Photo; locked if goal has check-ins), template quick-pick row at top.
- Validation inline. Save → `create_goal`/`update_goal`. Delete → `archive_goal` with confirm.
- Errors: `ERR_GOAL_LIMIT` → paywall sheet with `source: goal_limit`.

---

## 5. Memory (tab 3) — MVP

- Header: "Our story" + stats row (days together on the app, best streak, creature stage).
- Timeline (grouped by month, newest first, infinite scroll via `get_memory`):
  - **Proof cards:** photo (rounded, aspect fit), goal emoji + title, who + date, note.
  - **Milestone cards:** hatched, evolved (creature art at that stage), streak milestone, covered ("Sam covered for you"), fell asleep/woke up, partner joined, paused/resumed.
  - Day-complete events are condensed: one "✓ All done" tiny row per day (collapsed by default per week).
- Tap a proof → full-screen viewer (pinch zoom, share to camera roll for the **user's own** photos only, report for partner photos).
- Empty: "Your story starts with the first check-in."
- Photos are loaded via signed URLs (1 h) with an in-memory + disk cache keyed by `proof_path`.
- **P1:** weekly recap card, year recap, export as video.

---

## 6. Us (tab 4 — Settings) — MVP

Sections:
1. **Partner card:** names, avatars, "Together since {activated_at}", pending-invite management (show code, regenerate, share).
2. **Creature:** rename (`rename_creature`), species (locked: "More species with Plus — coming soon" **P1**).
3. **Notifications:** system status row (+`Open Settings`), toggles: Morning reminder (+ time picker), Partner check-ins; footnote about the 2/day cap.
4. **Break mode:** `Take a break` (1–14 days picker) / active break with `Resume`. Shows remaining pauses in the last 90 days.
5. **Plus:** status card; `Manage subscription` (opens App Store sheet), `Restore purchases`.
6. **Widgets:** how-to-add instructions with image; deep link `hatchling://home` not needed.
7. **Data & privacy:** `Share anonymous usage data` toggle (default on; off → PostHog opt-out), `Export my data`, `Delete account` (confirm w/ typed "DELETE"), `Privacy Policy`, `Terms`.
8. **Couple:** `End & archive this couple` (destructive, double confirm explaining history stays readable), `Past couples` list (read-only memory).
9. **Support:** `Send feedback` (mailto with app/version/device prefilled, no PII beyond what the user types), `Rate the app` (SKStoreReview, only after day-7 streak and once per version), `About` (version, build).
10. DEBUG only: environment banner, force-refresh, simulate time zone (not shipped in Release).

---

## 7. Evolution / Hatch screen (fullScreenCover)

- Triggered by `evolved`/`hatched` in `submit_checkin` responses, by realtime events, or by pushes (opens via deep link). Presented once per event (store last-seen event ids in UserDefaults).
- Layout: dim background, creature scales in with a gentle glow; text `{name} hatched!` / `{name} grew into a {StageName}!`; a **Share** button generates a 1080×1350 card image (creature + name + "Day {n} together" + app wordmark; **no partner names or photos**) via `ImageRenderer`; `Continue`.
- Reduce Motion: cross-fade only.
- If `hatched` and `name == null`: `Continue` leads to **Name creature** sheet (1–20 chars, suggestions: Mochi, Bean, Pip, Nori, Waffle).
- Analytics: `creature_hatched`, `creature_evolved {stage}`, `share_card_generated`.

---

## 8. Paywall (sheet) — MVP

- Triggered by: goal limit, stage cap bar, widget size lock, Settings, after first evolution (once, dismissible), deep link.
- Content: title "Hatchling Plus — for both of you", bullet benefits (see 07 §1), **one subscription covers both partners** callout with partner avatar, plans (monthly / yearly with "Save x%"; computed from store prices, never hard-coded), free trial label if the product has an introductory offer, `Continue` button, `Restore purchases`, Terms/Privacy links, price disclosure text required by Apple (auto-renewal wording from `11` copy).
- Use `RevenueCatUI.PaywallView` is **not** required; build a native SwiftUI paywall reading `Offerings.current` packages (`$rc_monthly`, `$rc_annual`) so design is controlled in-repo.
- States: loading offerings (skeleton), failed (retry + close), purchasing (disable UI), success (toast + close + refresh entitlements; server `has_plus` follows via webhook, so `EntitlementStore` trusts RevenueCat `CustomerInfo` locally immediately).
- Analytics: `paywall_viewed {source}`, `paywall_plan_selected`, `purchase_started`, `purchase_completed`, `purchase_failed`, `purchase_restored`.

---

## 9. Global components & behaviors

- **Toast:** bottom, 3 s default, supports action (Undo); one at a time (queue).
- **Error presentation:** inline for forms; toast for transient; full-screen retry only when no cached data.
- **Pull to refresh** on Home, Memory.
- **Haptics:** light impact on check, success notification on `fed`, soft impact on creature tap. Haptics follow the system haptics setting; Reduce Motion affects animation only.
- **Dark mode:** full support via semantic colors (see 11).
- **App icon / launch:** provided by human art; use placeholder egg glyph until then.
- **Widgets:** see 06.
