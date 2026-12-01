#!/bin/bash
#
# Doc guards for the agent check after merge (D-041): every build session outside the factory
# looks at each merged screen change the way the factory's Morning check does.
# Runs on macOS /bin/bash 3.2 and on CI's bash: no associative arrays, no mapfile.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FAILS=0
ok() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }
# has NAME TEXT REGEX (extended regex, case-sensitive); text reaches grep as a here-string
has() { if grep -Eq -- "$3" <<<"$2"; then ok "$1"; else fail "$1"; fi; }

build=$(cat "$ROOT/rules/build.md")
factory=$(cat "$ROOT/commands/factory.md")
setup=$(cat "$ROOT/rules/setup.md")
decisions=$(cat "$ROOT/factory/DECISIONS.md")

has "build.md runs the agent check after merge outside the factory" "$build" '^- \*\*Agent check after merge \(every session outside `/factory`\):\*\*'
has "a screen change is what the repo's vercel-ignore script counts" "$build" 'touches a file the repo.s `scripts/vercel-ignore\.sh` counts as a screen'
has "build config alone is not a screen change" "$build" 'A change to build config alone .* is not one\.'
has "it reuses the Morning check's per-row steps 1 to 6" "$build" '`/factory` > Morning check > Per row, steps 1 to 6'
has "a day session keeps no ledger row" "$build" 'No ledger row: only the night keeps a ledger\.'
has "a plain defect gets a Bug" "$build" 'A plain defect .* gets a Bug'
has "taste and cannot-check go to Zack, never as an ask" "$build" 'Never an ask: he is in the session, or he reads the status update\.'
has "the session summary carries the agent check results" "$build" 'tests, agent check results, residuals filed'
has "the Morning check points at the day-session rule" "$factory" 'rules/build\.md` > Agent check after merge, D-041'
has "setup.md asks a signed-in web app for a way in" "$setup" 'also sets `factory\.check\.start` \(and `sign_in`\)'
has "the decision log records D-041" "$decisions" '^## D-041: Every merge that changes a screen gets the agent check, day or night$'

if [[ "$FAILS" -gt 0 ]]; then
  printf '\n%s failed\n' "$FAILS"
  exit 1
fi
printf '\nall passed\n'
