# DECISIONS

Format: date · decision · why

- 2026-11-19 · Design language = the mercan/şeftali (coral/peach) palette shipped in the package (`11-copy-and-design.md`) · The package is the agreed source for this project.
- 2026-11-19 · Server region = Frankfurt (eu-central-1) · Closest to the target users and keeps data in the EU (GDPR).
- 2026-11-19 · No paywall in onboarding · Keep first-run friction low; the couple should feel the product before any ask.
- 2026-11-19 · Opus is used only for designing spec fixes and for the server security audit · Limited plan budget; everything else runs on Sonnet.
- 2026-11-19 · Apple Developer membership is bought after the iPhone foundation (M4) works · Avoid paying before there is something to run on a device.
- 2026-11-19 · Widget target includes `ios/DesignSystem/Creature` sources (per 09 M0) · The widget draws the creature with the same renderer as the app.
- 2026-11-19 · `swiftlint` and `swift-format` are not installed on this machine; they are only listed in `scripts/bootstrap.sh` · No new brew packages were allowed in M0; lint runs once installed.
