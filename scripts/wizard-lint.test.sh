#!/bin/bash
#
# Tests for the wizard lint (factory/skills/wizard/lint.mjs). It fails a stage that has the person
# paste a query and read back the result, confirm a fact an agent can read, or run another wizard,
# and names the stage. It passes stages that need hands: a secret typed silently, a vendor screen,
# a sign-in, a consent screen. The wizard skill's checklist runs it next to bash -n and shellcheck.
# Runs on macOS /bin/bash 3.2 and on CI's bash: no associative arrays, no mapfile.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SKILL_DIR="$ROOT/factory/skills/wizard"
LINT="$SKILL_DIR/lint.mjs"
FIX="$SKILL_DIR/lint-fixtures"
FAILS=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
ok() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }
# has NAME TEXT REGEX (extended regex, case-sensitive); text reaches grep as a here-string
has() { if grep -Eq -- "$3" <<<"$2"; then ok "$1"; else fail "$1"; fi; }
# lacks NAME TEXT REGEX
lacks() { if grep -Eq -- "$3" <<<"$2"; then fail "$1"; else ok "$1"; fi; }
# is NAME GOT WANT
is() { if [[ "$2" == "$3" ]]; then ok "$1"; else fail "$1 (got: $2)"; fi; }
# lint FILE...: sets OUT (stdout and stderr) and RC
lint() { OUT=$(node "$LINT" "$@" 2>&1); RC=$?; }

# ── paste-a-query ──
lint "$FIX/fail-paste-query.sh"
is "a paste-a-query stage fails the lint" "$RC" "1"
has "it names the stage" "$OUT" 'stage 2 "Check the stamp row": paste-a-query'
has "pasted SQL makes a read-back stage a query hand-off" "$OUT" 'stage 3 "Check the count": paste-a-query'
lacks "the vendor-key stage before it passes" "$OUT" 'stage 1 '

# ── confirm-a-fact ──
lint "$FIX/fail-confirm-fact.sh"
is "a confirm-a-fact stage fails the lint" "$RC" "1"
has "a PR-merged check is named" "$OUT" 'stage 2 "Check the build PR": confirm-a-fact'
has "an issue-Done check is named" "$OUT" 'stage 3 "Check the issue": confirm-a-fact'
has "a setting-on check is named" "$OUT" 'stage 4 "Check the schedule": confirm-a-fact'
lacks "the routine-page stage passes" "$OUT" 'stage 1 '

# ── run-another-wizard ──
lint "$FIX/fail-run-another-wizard.sh"
is "a run-another-wizard stage fails the lint" "$RC" "1"
has "it names the stage" "$OUT" 'stage 2 "Run the token wizard": run-another-wizard'
lacks "the sign-in stage passes" "$OUT" 'stage 1 '

# ── stages that need hands pass ──
lint "$FIX/pass-hands.sh"
is "a wizard of hands stages passes" "$RC" "0"
lacks "no stage of it is named" "$OUT" 'stage [0-9]+ '
lint "$FIX/pass-hands-edge.sh"
is "hands stages that only look like agent work pass" "$RC" "0"
lacks "no stage of them is named" "$OUT" 'stage [0-9]+ '
cp "$FIX/pass-hands-edge.sh" "$TMP/renamed-copy.sh"
lint "$TMP/renamed-copy.sh"
is "a wizard that runs another wizard file fails, even a copy of this one" "$RC" "1"
has "the copy's run line is named" "$OUT" 'stage 7 "Sign in to the vendor CLI": run-another-wizard'
lint "$FIX/pass-warnings.sh"
is "warnings, a phone check and comments pass" "$RC" "0"
lacks "no stage of it is named either" "$OUT" 'stage [0-9]+ '
lint "$ROOT/scripts/wizard-lint.test.sh"
is "a script with no stages passes" "$RC" "0"
has "it says there was nothing to lint" "$OUT" 'no stage\(\) calls found'
lint "$SKILL_DIR/template.sh"
is "the skill's own template passes" "$RC" "0"

# ── several files, and bad input ──
lint "$FIX/pass-hands.sh" "$FIX/fail-paste-query.sh"
is "one failing file fails the run" "$RC" "1"
has "each failure names its file" "$OUT" 'fail-paste-query\.sh: stage 2 '
lint
is "no file is a usage error" "$RC" "2"
lint "$FIX/no-such-wizard.sh"
is "a missing file is an error, not a pass" "$RC" "2"

# ── the skill's checklist runs it next to bash -n and shellcheck ──
skill=$(cat "$SKILL_DIR/SKILL.md")
step4=$(awk 'index($0, "### 4. Verify and hand off") == 1 { on = 1; next } on && /^##/ { exit } on { print }' <<<"$skill")
check=$(grep -E 'bash -n <script>' <<<"$step4")
has "step 4 runs bash -n" "$check" 'bash -n <script>'
has "step 4 runs shellcheck" "$check" 'shellcheck'
has "step 4 runs the lint on the same line" "$check" 'node <skill folder>/lint\.mjs <script>'
has "step 4 says what the lint fails" "$step4" 'paste a query and read back the result, confirm a fact an agent can read, or run another wizard'
has "step 4 says the lint is a heuristic" "$step4" 'heuristic'

if [[ "$FAILS" -gt 0 ]]; then
  printf '\n%s failed\n' "$FAILS"
  exit 1
fi
printf '\nall passed\n'
