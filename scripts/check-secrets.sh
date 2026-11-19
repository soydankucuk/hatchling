#!/usr/bin/env bash
# Fails if secrets are tracked by git or look committed. Run before every commit.
set -uo pipefail
cd "$(dirname "$0")/.."
fail=0
tracked=$(git ls-files | grep -E '(^|/)(\.env|Secrets\.xcconfig)$|\.(p8|pem)$' || true)
if [[ -n "$tracked" ]]; then echo "Forbidden files tracked:"; echo "$tracked"; fail=1; fi
pat='(sb_secret_[A-Za-z0-9_-]{10,}|service_role[^A-Za-z0-9]{0,5}eyJ[A-Za-z0-9_.-]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|sk_live_[A-Za-z0-9]{10,}|appl_[A-Za-z0-9]{20,}|phc_[A-Za-z0-9]{20,}|https://[a-f0-9]{16,}@[a-z0-9.]*sentry\.io)'
hits=$( { git ls-files -z --cached --others --exclude-standard | xargs -0 grep -nIE "$pat" -- 2>/dev/null; } | grep -v '^scripts/check-secrets.sh:' || true)
if [[ -n "$hits" ]]; then echo "Possible secrets:"; echo "$hits"; fail=1; fi
[[ $fail -eq 0 ]] && echo "check-secrets: clean"
exit $fail
