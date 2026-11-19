#!/usr/bin/env bash
# Installs dev tools on macOS via Homebrew. Safe to re-run.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname)" != "Darwin" ]]; then echo "macOS only; install tools manually." >&2; exit 1; fi
command -v brew >/dev/null || { echo "Install Homebrew first: https://brew.sh" >&2; exit 1; }
brew install xcodegen swiftlint swift-format deno
brew install supabase/tap/supabase
command -v docker >/dev/null || echo "NOTE: install Docker Desktop (needed for 'supabase start')."
[[ -f ios/Config/Secrets.xcconfig ]] || cp ios/Config/Secrets.xcconfig.example ios/Config/Secrets.xcconfig
xcodegen generate
echo "Done. Next: supabase start && supabase db reset"
