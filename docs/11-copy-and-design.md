# 11 — Design System, Creature Spec, Copy

## 1. Design tokens

### 1.1 Colors (semantic; define in `Assets.xcassets` as color sets with light/dark, expose via `Color.hl.*`)
| Token | Light | Dark | Use |
|---|---|---|---|
| `background` | #FFF8F0 | #1C1A1F | screen background |
| `surface` | #FFFFFF | #2A2730 | cards, sheets |
| `surfaceAlt` | #FFF0E3 | #36323D | inputs, chips |
| `textPrimary` | #2B2430 | #F5EFE8 | main text |
| `textSecondary` | #6B6070 | #B8AEBB | secondary text |
| `brand` | #FF8A6B | #FF9C82 | primary button fill, accents |
| `onBrand` | #2B2430 | #2B2430 | text on `brand` (dark text for contrast ≥ 4.5:1) |
| `brandSoft` | #FFE3DA | #4A3338 | tinted backgrounds |
| `accent` | #8E7CF3 | #A99BFF | Plus, highlights |
| `success` | #2FA36B | #5ED69C | completed states |
| `warning` | #C98A12 | #F5B84B | rescue/sleepy hints |
| `danger` | #D2453B | #FF7A70 | destructive |
| `divider` | #2B243014 | #F5EFE81F | separators |

Avatar colors (index 0–7): coral #FF8A6B, peach #FFB86B, butter #F7D154, mint #6FD0A5, sky #66B8F0, lavender #8E7CF3, pink #F27BB0, slate #7A8AA8.

### 1.2 Typography
System font with `.rounded` design (`.fontDesign(.rounded)`), Dynamic Type text styles only (no fixed sizes): largeTitle (bold), title (bold), title2 (semibold), headline (semibold), body, callout, subheadline, footnote, caption. Numbers in XP/streak use `.monospacedDigit()`. Invite code uses `.monospaced` design, size `.title`, letter spacing 2.

### 1.3 Layout
Spacing scale: 4, 8, 12, 16, 20, 24, 32, 48. Screen horizontal padding 20. Corner radius: button 16, card 20, sheet 28, chip 12, avatar circle. Elevation: cards use `surface` + shadow `y:4 blur:12 opacity:0.06` (light only). Minimum touch target 44×44. Safe areas respected.

### 1.4 Motion
`fast` 0.15 s easeOut · `base` spring(response 0.35, dampingFraction 0.8) · `slow` 0.6 s easeInOut. Reduce Motion: replace transforms with 0.2 s opacity fades; disable looping animations (creature shows a static pose).

### 1.5 Components (build in `DesignSystem/Components`, each with `#Preview`)
`PrimaryButton` (brand fill, onBrand text, loading state), `SecondaryButton` (surfaceAlt), `DestructiveButton`, `TextLinkButton`, `Card`, `SectionHeader`, `ProgressBar(value:)`, `Chip`, `AvatarDot(color:, filled:)`, `StatusPill`, `Toast` + `ToastCenter` (queue, action button), `EmptyState(icon,title,body,cta)`, `SkeletonView`, `CheckButton(state:)` (empty / done / locked, 44 pt, haptic), `StickerButton`, `CodeField` (8 chars), `OTPField` (6 digits), `GoalRow`, `StatChip`.

### 1.6 Haptics
`Haptics.light()` on check, `.success()` when day completes, `.soft()` on creature tap, `.warning()` on destructive confirm. Respect system haptics setting.

---

## 2. Brand voice (copy rules)
Warm, playful, short. Second person. Never shame or pressure ("you forgot" is banned; "Mochi is waiting for you" is fine). No exclamation marks in errors. Max ~12 words per line where possible. Use the partner's display name (`{partner}`) and creature name (`{creature}`, fallback "your egg"/"your creature"). Emoji sparingly (one per string max, and not in errors).

---

## 3. Creature spec (`BlobCreatureRenderer`)

Visual state: `CreatureVisualState { stage: 0…4, mood: egg|happy|waiting|celebrating|sleepy, crackLevel: 0…3, tint: Color, isStatic: Bool }`. Protocol `CreatureRenderer { associatedtype Body: View; func body(_ s: CreatureVisualState) -> Body }` so a Rive renderer can replace it later.

Draw in a 200×200 logical canvas, scaled to fit; fills only (flat style), no gradients except the stage‑4 aura.
| Stage | Shapes |
|---|---|
| 0 Egg | ellipse 90×116 `#FFF1DC`, 3 speckle circles `#F2D9B8`; crack lines per `crackLevel` (0 none, 1 hairline, 2 two lines, 3 wide crack with light); `crackLevel = 3` when XP ≥ 85% of hatch threshold, 2 ≥ 65%, 1 ≥ 35% |
| 1 Hatchling | rounded blob 96×84 (squircle), belly patch lighter 40%, eyes 10 pt, blush circles, no ears |
| 2 Pup | blob 124×108, two small triangular ears with rounded tips, same face |
| 3 Buddy | blob 150×132, ears, small curled tail, tiny feet |
| 4 Guardian | blob 168×148, ears, tail, soft radial aura ring (`brandSoft`) pulsing 4 s |
Body color default `#FFB59A` (belly `#FFD9C9`), eyes `#2B2430`, blush `#FF8A8A` @ 35%. Dark mode uses the same body colors (they are pastel on dark surfaces).

Moods:
- `egg`: wobble rotation ±4° every 2.4 s (ease in-out), tiny shadow ellipse beneath.
- `happy`: smile arc, breathing scaleY 1.0↔1.03 over 3 s, blink (eyes close 120 ms) at randomized 4–6 s intervals seeded by creature id (deterministic in tests).
- `waiting`: eyes shifted toward the screen edge on the partner side of the avatar dots, a small "…" bubble; gentle side sway.
- `celebrating`: two bounces (translateY −24 pt, 0.35 s each) + 6 sparkles that fade, **once** per trigger; then returns to `happy`.
- `sleepy`: eyes as closed arcs, body desaturated 25%, slow breathing (4 s), floating "z" glyphs (3 staggered).
Widgets/static (`isStatic = true`): single pose, no animation.

Accessibility labels: `"{name ?? "Egg"}, {Stage name}, {mood description}"`, e.g. "Mochi, a Buddy, waiting for you". Stage names: Egg, Hatchling, Pup, Buddy, Guardian.

Previews required: 5 stages × 5 moods grid + dark mode + Dynamic Type XXL container.

---

## 4. Goal templates
File: `docs/assets/GoalTemplates.json` → `ios/Resources/GoalTemplates.json`. Decode into `GoalTemplate { key, kind, emoji, title, verification, suggestedDays }`. Template titles are user-editable once added (stored as the goal's own `title`).

## 5. Copy catalog (English; keys are stable identifiers in `Localizable.xcstrings`)

### 5.1 Onboarding
| Key | String |
|---|---|
| onb.p1.title | Grow something together |
| onb.p1.body | One creature. Two people. Tiny daily goals. |
| onb.p2.title | Small goals, shared wins |
| onb.p2.body | Do your goals. Your creature grows when you both show up. |
| onb.p3.title | Always on your home screen |
| onb.p3.body | Check in on each other with a glance. |
| onb.continue | Continue |
| onb.getStarted | Get started |
| onb.haveCode | I have an invite code |
| auth.apple | Sign in with Apple |
| auth.email | Continue with email |
| auth.email.placeholder | you@example.com |
| auth.sendCode | Send code |
| auth.code.title | Enter the 6-digit code |
| auth.code.sentTo | We sent it to {email} |
| auth.resend | Resend code |
| auth.resendIn | Resend in {seconds}s |
| auth.legal | By continuing you agree to the Terms and Privacy Policy. |
| profile.title | What should your partner call you? |
| profile.name | Your name |
| profile.color | Pick your color |
| profile.timezone | Your time zone is set automatically: {tz}. |
| egg.title | Start your egg |
| egg.start | Start an egg |
| egg.start.sub | Invite your partner to hatch it together. |
| egg.join | I have a code |
| egg.join.sub | Join your partner's egg. |
| egg.code.invalidChars | Codes don't use 0, 1, I, L or O. |
| invite.title | Your egg needs a partner to hatch |
| invite.body | You can start without them. Your egg grows slower alone. |
| invite.share | Share invite |
| invite.copyLink | Copy link |
| invite.solo | Start on my own |
| invite.copied | Copied |
| invite.shareText | I started an egg for us 🥚 Join me and let's hatch it together: {url} |
| invite.preview | {name} invited you to hatch an egg. |
| invite.join | Join {name} |
| notif.prime.title | Gentle nudges, never spam |
| notif.prime.body | At most two notifications a day. Quiet from 10 pm to 7 am. |
| notif.prime.allow | Turn on notifications |
| notif.prime.skip | Not now |
| goals.first.title | Pick your first goals |
| goals.first.sub | Start small. You can change them anytime. |

### 5.2 Home
| Key | String |
|---|---|
| home.today | Today |
| home.allDone | All done today |
| home.streak | {n}-day streak |
| home.partnerDay.behind | {partner}'s day starts in {hours}h |
| home.partnerDay.ahead | {partner} is already on tomorrow |
| home.partnerGoals | {partner}'s goals |
| home.nameCreature | Name your hatchling |
| home.xp | {current} / {next} XP |
| home.maxFree | Max level on Free |
| home.addFirstGoal | Add your first goal |
| home.addFirstGoal.sub | Pick a goal to start growing. |
| home.offline | Offline — showing last update |
| home.paused | On a break until {date} |
| home.resume | Resume |
| home.sleepy | {creature} is sleeping. Do something together to wake them. |
| home.rescue | {partner} missed {day}. Cover for them? |
| home.rescue.tokens | {n} cover tokens left |
| home.nudgeReceived | {partner} sent you {sticker} |
| home.pendingInvite | Your egg is waiting for a partner |
| checkin.marked | Marked “{goal}” |
| checkin.undo | Undo |
| checkin.sent | Sent to {partner} |
| proof.title | Show {partner} |
| proof.camera | Take a photo |
| proof.library | Choose a photo |
| proof.note | Add a note (optional) |
| proof.send | Send to {partner} |
| proof.retake | Retake |
| proof.cameraDenied | Camera access is off. You can choose a photo instead, or turn it on in Settings. |
| nudge.title | Send {partner} a little push |
| nudge.sent | Sent to {partner} |
| nudge.sentInApp | Sent — they'll see it in the app |
| nudge.limit | You already nudged them about this today |
| cover.title | Keep the streak alive |
| cover.body | Use 1 cover token to cover {day} for {partner}. |
| cover.confirm | Cover for {partner} |
| cover.later | Not now |

### 5.3 Creature lines (speech bubble; rotate deterministically by day index)
| Key | Strings (one per variant) |
|---|---|
| creature.line.egg | “Something is stirring in here…” · “Warm and cozy.” · “Almost ready?” |
| creature.line.happy | “Today feels good.” · “You two are the best.” · “Let's do this together.” |
| creature.line.waiting | “{partner} is on their way.” · “Waiting for one more check-in…” · “Almost there!” |
| creature.line.celebrating | “We did it!” · “All done. Best day.” · “High five!” |
| creature.line.sleepy | “Zzz… wake me when you're together.” · “Dreaming of you two…” |

### 5.4 Goals, Memory, Us
| Key | String |
|---|---|
| goals.shared | Shared |
| goals.mine | Mine |
| goals.partnerReadonly | {partner}'s |
| goals.counter | {used}/{max} shared · {usedP}/{maxP} personal |
| goals.morePlus | Get more with Plus |
| goals.empty | Pick a goal to start growing |
| goals.editor.new | New goal |
| goals.editor.title | Goal title |
| goals.editor.schedule | Repeat |
| goals.editor.verification | How to check in |
| goals.verify.honor | Tap |
| goals.verify.proof | Photo |
| goals.verify.locked | Can't change after the first check-in |
| goals.archive | Archive |
| goals.archive.confirm | Archive this goal? Past check-ins stay in your story. |
| memory.title | Our story |
| memory.empty | Your story starts with the first check-in. |
| memory.hatched | {creature} hatched |
| memory.evolved | {creature} grew into a {stage} |
| memory.streak | {n} days in a row |
| memory.covered | {partner} covered for you |
| memory.fellAsleep | {creature} fell asleep |
| memory.wokeUp | {creature} woke up |
| memory.partnerJoined | {partner} joined |
| memory.paused | Took a break |
| memory.resumed | Back together |
| memory.report | Report photo |
| memory.reported | Thanks — we'll review it. |
| us.partner | Your partner |
| us.since | Together since {date} |
| us.creature.rename | Rename {creature} |
| us.notifications | Notifications |
| us.morning | Morning reminder |
| us.partnerCheckins | When {partner} checks in |
| us.cap | We send at most two reminders a day. |
| us.break | Take a break |
| us.break.sub | Pause streaks for up to 14 days. You can still check in. |
| us.break.days | {n} days |
| us.break.left | {n} breaks left in the last 90 days |
| us.plus | Hatchling Plus |
| us.restore | Restore purchases |
| us.manage | Manage subscription |
| us.export | Export my data |
| us.delete | Delete account |
| us.delete.confirm | This permanently deletes your account and photos. Type DELETE to confirm. |
| us.archive | End & archive this couple |
| us.archive.confirm | This ends your shared egg for both of you. Your story stays readable. |
| us.past | Past stories |
| us.feedback | Send feedback |
| us.analytics | Share anonymous usage data |
| us.version | Version {version} ({build}) |

### 5.5 Evolution
| Key | String |
|---|---|
| evo.hatched | {creature} hatched! |
| evo.hatched.unnamed | Your egg hatched! |
| evo.evolved | {creature} grew into a {stage}! |
| evo.share | Share |
| evo.continue | Continue |
| evo.name.title | Name your hatchling |
| evo.name.suggestions | Mochi, Bean, Pip, Nori, Waffle |
| evo.shareCard.line | Day {n} together |

### 5.6 Paywall (Apple-compliant disclosure included)
| Key | String |
|---|---|
| paywall.title | Hatchling Plus — for both of you |
| paywall.subtitle | One subscription covers you and {partner}. |
| paywall.b1 | Grow to the Guardian stage |
| paywall.b2 | Up to 3 shared + 3 personal goals each |
| paywall.b3 | All widgets, including the lock screen |
| paywall.b4 | Support a tiny indie app |
| paywall.plan.monthly | Monthly |
| paywall.plan.yearly | Yearly · save {percent}% |
| paywall.trial | {days} days free, then {price}/{period} |
| paywall.continue | Continue |
| paywall.trial.cta | Start free trial |
| paywall.restore | Restore purchases |
| paywall.footnote | Plus is tied to the account that subscribed. |
| paywall.legal | Payment will be charged to your Apple ID account at confirmation of purchase. Subscriptions renew automatically unless canceled at least 24 hours before the end of the current period. Manage or cancel anytime in your Apple ID settings. |
| paywall.terms | Terms of Use |
| paywall.privacy | Privacy Policy |

### 5.7 Push notifications (title · body; variants rotate)
| Type | Title | Body |
|---|---|---|
| nudge (cheer) | {partner} | sent you a cheer 📣 for “{goal}” |
| nudge (hug) | {partner} | sent you a hug 🤗 |
| nudge (you_got_this) | {partner} | says you've got this 💪 |
| nudge (miss_you) | {partner} | is thinking of you 💛 |
| nudge (proud) | {partner} | is proud of you 🥹 |
| partner_checked_in | {creature} | {partner} just checked in. Your turn? |
| morning_reminder v1 | Good morning | {creature} is looking forward to today. |
| morning_reminder v2 | New day, small goals | Two minutes now keeps {creature} smiling. |
| morning_reminder v3 | {creature} says hi | Ready when you are. |
| morning_reminder v4 | Today's goals are waiting | Start with the easy one. |
| hatched | It hatched! | Your egg has hatched. Come say hi. |
| evolved | {creature} grew up | {creature} just became a {stage}. |
| rescue_available | {partner} missed {day} | You can cover for them and keep your streak. |
| partner_joined | {partner} joined | Your egg is on its way to hatching. |
| fell_asleep | {creature} fell asleep | Check in together to wake them up. |

### 5.8 Errors (mapped from `ServerErrorCode`)
| Code | String |
|---|---|
| offline | You're offline. We'll sync when you're back. |
| ERR_UNAUTHENTICATED | Please sign in again. |
| ERR_VALIDATION | That didn't look right. Please check and try again. |
| ERR_INVITE_INVALID | That code doesn't work. Check it or ask for a new one. |
| ERR_INVITE_OWN | That's your own invite. Share it with your partner. |
| ERR_INVITE_RATE_LIMITED | Too many tries. Please wait a bit and try again. |
| ERR_ALREADY_IN_COUPLE | You already have an egg. End it in Settings to start a new one. |
| ERR_GOAL_LIMIT | You've reached the goal limit on Free. |
| ERR_GOAL_NOT_SCHEDULED | That goal isn't scheduled for today. |
| ERR_ALREADY_CHECKED_IN | You already checked in for this goal today. |
| ERR_LATE_WINDOW_CLOSED | It's too late to check in for that day. |
| ERR_PROOF_MISSING | The photo didn't upload. Please try again. |
| ERR_NUDGE_LIMIT | You already nudged them about this today. |
| ERR_NO_COVER_TOKENS | No cover tokens left this month. |
| ERR_NOT_RESCUABLE | That day can't be covered anymore. |
| ERR_PAUSE_LIMIT | You've used all breaks for now. |
| ERR_TZ_COOLDOWN | Time zone changed recently. Try again later. |
| ERR_TZ_INVALID | We couldn't read your time zone. Please try again. |
| ERR_NOT_IN_COUPLE | You don't have an egg yet. |
| ERR_COUPLE_NOT_ACTIVE | This works once your partner has joined. |
| ERR_FORBIDDEN | You can't change that. |
| ERR_GOAL_NOT_FOUND | That goal isn't available anymore. |
| ERR_CANNOT_COVER_SELF | Only your partner can cover for you. |
| ERR_ALREADY_PAUSED | You're already on a break. |
| ERR_NOT_PAUSED | You're not on a break. |
| auth.cancelled | (silent: no message shown) |
| auth.generic | We couldn't sign you in. Please try again. |
| generic | Something went wrong. Please try again. |
