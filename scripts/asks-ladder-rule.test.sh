#!/bin/bash
#
# Doc guards for the ask ladder: one rule file, rules/asks.md, holds the ladder and the four-way
# test. The core block binds every session to it in three lines, and the factory, the wizard skill
# and the reply style point at it instead of carrying a second copy of the ladder.
# Runs on macOS /bin/bash 3.2 and on CI's bash: no associative arrays, no mapfile.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FAILS=0
ok() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }
# has NAME TEXT REGEX (extended regex, case-sensitive); text reaches grep as a here-string
has() { if grep -Eq -- "$3" <<<"$2"; then ok "$1"; else fail "$1"; fi; }
# lacks NAME TEXT REGEX
lacks() { if grep -Eq -- "$3" <<<"$2"; then fail "$1"; else ok "$1"; fi; }
# is NAME GOT WANT
is() { if [[ "$2" == "$3" ]]; then ok "$1"; else fail "$1 (got: $2)"; fi; }
# between TEXT START END: the lines from the one starting with START up to, not including, the
# next one starting with END
between() { awk -v s="$2" -v e="$3" 'on && index($0, e) == 1 { exit } index($0, s) == 1 { on = 1 } on { print }' <<<"$1"; }

asks=$(cat "$ROOT/rules/asks.md" 2>/dev/null)
core=$(cat "$ROOT/AGENTS.workflow.md")
factory=$(cat "$ROOT/commands/factory.md")
skill=$(cat "$ROOT/factory/skills/wizard/SKILL.md")
style=$(cat "$ROOT/output-styles/exec-brief.md")

# ── rules/asks.md: the ladder, the four-way test, the copy-or-run rule ──
has "asks.md has rung 1: do it" "$asks" '^1\. \*\*Do it\.\*\*'
has "asks.md has rung 2: ask once, in the chat" "$asks" '^2\. \*\*Ask once, in the chat\.\*\*'
has "asks.md has rung 3: nobody there, do everything up to the yes" "$asks" '^3\. \*\*Nobody there: do everything up to the yes\.\*\*'
has "asks.md has rung 4: a card only when it passes the four-way test" "$asks" '^4\. \*\*A card only when it passes the four-way test\.\*\*'
has "asks.md has rung 5: a wizard only for the stages that survive the cut" "$asks" '^5\. \*\*A wizard only for the stages that survive the cut\.\*\*'
has "asks.md has the four-way test" "$asks" '^## The four-way test$'
has "the test names his hands on a physical device" "$asks" '\*\*His hands on a physical device:?\*\*'
has "the test names a secret or sign-in in his name" "$asks" '\*\*A secret or sign-in in his name:?\*\*'
has "the test names his money" "$asks" '\*\*His money:?\*\*'
has "the test names a product judgment only he can make" "$asks" '\*\*A product judgment only he can make:?\*\*'
has "a copy-or-run card is agent work" "$asks" 'A card whose steps are copy this prompt or run this command is agent work'
has "a report is never a card" "$asks" 'A report of what was done or found is never a card'

# ── one full copy: no other rule, command, skill or style carries the ladder's rungs ──
copies=$(cd "$ROOT" && grep -rlE '^3\. \*\*Nobody there: do everything up to the yes' \
  AGENTS.workflow.md commands rules factory output-styles caspian codex templates 2>/dev/null | sort | tr '\n' ' ')
is "rules/asks.md is the only full copy of the ladder" "$copies" "rules/asks.md "

# ── the core block: three lines that bind every session and point at the rule ──
core_asks=$(between "$core" '### Asks' '### ')
# README: the core block is kept to 60 lines; it loads in every session
is "the core block stays within 60 lines" "$(( $(wc -l <"$ROOT/AGENTS.workflow.md") <= 60 ))" "1"
is "the core block's Asks section has three lines" "$(grep -c '^- ' <<<"$core_asks")" "3"
has "the core block points at rules/asks.md" "$core_asks" '~/Developer/dev-workflow/rules/asks\.md'
has "the core block says do it" "$core_asks" 'Do it when it is inside the ask and easy to undo'
has "the core block says ask once in chat" "$core_asks" 'asked once, in the chat'
has "the core block says do everything up to the yes" "$core_asks" 'With nobody there, do everything up to the yes'
has "the core block allows a card only on the four-way test" "$core_asks" 'A card only when it passes the four-way test'
has "the core block allows a wizard only for what survives the cut" "$core_asks" 'A wizard only for the stages that survive the cut'

# ── the others point at it instead of restating it ──
factory_ask=$(between "$factory" '**Is it an ask?**' '**Every ask hangs')
has "the factory's Is it an ask? points at rules/asks.md" "$factory_ask" 'rules/asks\.md'
has "the wizard skill points at rules/asks.md" "$skill" 'rules/asks\.md'
has "the reply style points at rules/asks.md" "$style" 'rules/asks\.md'
for name in factory skill style; do
  eval "text=\$$name"
  lacks "the $name file keeps no copy of the ladder's rungs" "$text" '\*\*Nobody there: do everything up to the yes\.\*\*|\*\*A wizard only for the stages that survive the cut\.\*\*'
done

# ── a setting on a signed-in page is agent work after a yes that names it (standing approval 3) ──
signed=$(between "$asks" '## A setting on a signed-in page' '## ')
has "asks.md has the signed-in page rule" "$asks" '^## A setting on a signed-in page$'
has "it names the pages" "$signed" 'GitHub repo settings, Vercel, the routines page, Linear, a database dashboard'
has "it is agent work through the browser" "$signed" 'is agent work, through the browser'
has "it waits for a yes in chat that names the exact setting" "$signed" 'after his yes in chat names the exact setting'
has "the agent reads the setting back afterwards" "$signed" 'reads the setting back'
has "it rests on Zack's yes to the plan, not an unnamed approval" "$signed" 'Zack.s yes of 2026-12-02 \(agent-does-it-first plan, Part B4\)'
lacks "it cites no standing approval that build.md does not define" "$signed" 'standing approval 3'
has "it never changes a setting without a yes" "$signed" 'never lets it change a setting without one'
has "it uses the browser that carries his sign-ins" "$signed" 'the browser that carries his sign-ins'
has "a sign-in page makes the sign-in the one hands step" "$signed" 'the sign-in is the one hands step'
has "with nobody there, it files one ask naming the setting" "$signed" 'With nobody there to say yes .*file one ask that names the exact setting'
for kept in 'typing or reading a secret' 'a sign-in' 'a consent screen' 'a purchase' 'an agreement'; do
  has "the browser never does $kept" "$signed" "Never through the browser: .*$kept"
done
chunks=$(cat "$ROOT/rules/chunks.md")
wiz=$(between "$chunks" '**Wizards for human procedures.**' '**Landing')
lacks "chunks.md no longer calls a dashboard setting a procedure" "$wiz" 'a dashboard or console setting'
has "chunks.md says a signed-in settings page is not a vendor screen" "$wiz" 'A setting on a page where Zack is already signed in is not a procedure'
has "the wizard skill says a signed-in settings page is not a vendor screen" "$skill" 'A setting on a page where Zack is already signed in is not a vendor screen'
has "the wizard skill has the agent set it through the browser" "$skill" 'through the browser after his yes in chat names the exact setting, then reads it back'

if [[ "$FAILS" -gt 0 ]]; then
  printf '\n%s failed\n' "$FAILS"
  exit 1
fi
printf '\nall passed\n'
