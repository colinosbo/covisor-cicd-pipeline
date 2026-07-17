#!/usr/bin/env bash
# Pre-push guard: greps staged files for common secret patterns and blocks the
# commit if any are found. Wire it up as a pre-commit hook or run manually:
#   bash scripts/preflight-secret-scan.sh
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

# Patterns for high-signal secret formats (extend as needed).
patterns='sk_live_[0-9A-Za-z]{16,}|whsec_[0-9A-Za-z]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----|xox[baprs]-[0-9A-Za-z-]{10,}|ghp_[0-9A-Za-z]{36}'

# Scan staged content only (falls back to whole tree if nothing staged).
files=$(git diff --cached --name-only --diff-filter=ACM 2>/dev/null || true)
[ -z "$files" ] && files=$(git ls-files)

hits=""
while IFS= read -r f; do
  [ -f "$f" ] || continue
  if grep -HnEI "$patterns" "$f" >/dev/null 2>&1; then
    hits="$hits\n$(grep -HnEI "$patterns" "$f")"
  fi
done <<< "$files"

if [ -n "$hits" ]; then
  echo "❌ Potential secrets detected — commit blocked:"
  echo -e "$hits"
  echo "Remove the secret (use a secret store / env var) and try again."
  exit 1
fi
echo "✅ No secret patterns found."
