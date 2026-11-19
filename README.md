# Hatchling

iOS app (SwiftUI, iOS 17+) where two people complete small daily goals and grow one shared creature. Backend: Supabase. Specs live in `docs/`; start with `CLAUDE.md` and `docs/09-build-plan.md`.

## Prerequisites (macOS)
- Xcode 15+ and Docker Desktop
- Tools: `scripts/bootstrap.sh` installs xcodegen, swiftlint, swift-format, deno and the Supabase CLI via Homebrew.

## Setup
```
scripts/bootstrap.sh                 # tools + config files + project generation
xcodegen generate                    # creates Hatchling.xcodeproj (git-ignored)
supabase start                       # local backend (Docker)
supabase db reset                    # apply migrations + seed
```

## Environment files (never committed)
- `.env` — backend/script secrets. Copy from `.env.example`.
- `ios/Config/Secrets.xcconfig` — app keys. Copy from `ios/Config/Secrets.xcconfig.example`.
- Debug builds point to the local Supabase (`http://127.0.0.1:54321`); get the anon key from `supabase status`.

## Tests and checks
```
supabase test db                                   # pgTAP
deno test --allow-env supabase/functions           # Edge Functions
xcodebuild -scheme Hatchling -destination 'platform=iOS Simulator,name=iPhone 15' test
swiftlint --strict && swift-format lint -r ios
scripts/check-secrets.sh                           # run before every commit
```

Decisions are logged in `docs/DECISIONS.md`.
