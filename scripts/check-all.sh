#!/usr/bin/env bash
# Every check before a deploy (there is no CI): API, web, then end-to-end against the real stack.
# Needs Postgres and Redis running locally. Stops at the first failing step.
#   scripts/check-all.sh            everything (~4 min)
#   SKIP_E2E=1 scripts/check-all.sh  without Playwright
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

step() { printf '\n==> %s\n' "$*"; }

cd "$ROOT/api"
step "API: rspec";    bundle exec rspec
step "API: rubocop";  bundle exec rubocop
step "API: brakeman"; bundle exec brakeman -q --no-pager

cd "$ROOT/web"
step "Web: unit tests (vitest)"; npm test
step "Web: lint";                npm run lint
step "Web: type check";          npx tsc --noEmit
step "Web: production build";    npm run build
step "Web: bundle budget";       npm run size

if [ -z "${SKIP_E2E:-}" ]; then
  step "End-to-end (Playwright)"; npm run e2e
fi

printf '\nAll checks passed.\n'
