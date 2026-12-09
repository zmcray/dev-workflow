#!/bin/bash
#
# Doc guards for the wizard bar (D-045) and the wizard hand-off (D-046): a step that needs the person's hands gets a wizard script
# only when it is long or unfamiliar. A short procedure is a chat message or the steps of a Pulse
# ask, the agent runs every check itself, and a wizard trimmed below the bar is deleted.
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

# between TEXT START END: the lines from the one starting with START up to, not including, the
# next one starting with END
between() { awk -v s="$2" -v e="$3" 'on && index($0, e) == 1 { exit } index($0, s) == 1 { on = 1 } on { print }' <<<"$1"; }

chunks=$(cat "$ROOT/rules/chunks.md")
skill=$(cat "$ROOT/factory/skills/wizard/SKILL.md")
factory=$(cat "$ROOT/commands/factory.md")
packets=$(cat "$ROOT/commands/packets.md")
packet=$(cat "$ROOT/factory/templates/build-packet.md")
manual=$(cat "$ROOT/factory/MANUAL.md")
decisions=$(cat "$ROOT/factory/DECISIONS.md")
step5=$(between "$factory" '## Step 5: Close the shift' '## Step 6')
wiz=$(between "$step5" '2b. **Write the wizards' '3. **File the asks')

lacks "chunks.md no longer gives every procedure a wizard" "$chunks" 'Every procedure gets a'
has "chunks.md gives a wizard only above the bar" "$chunks" 'A procedure gets a \*\*wizard\*\* only when it clears the bar'
has "chunks.md says what clears the bar" "$chunks" 'a secret to type silently, several vendor screens to walk, or a value to capture and write somewhere'
has "chunks.md has the rough test" "$chunks" 'five lines or fewer with nothing to capture get no wizard'
has "chunks.md sends short steps to chat or the Pulse ask" "$chunks" 'the hands steps go in the chat message when Zack is in the session, or in the steps of the issue.s `human_step` ask in Pulse when nobody is'
has "chunks.md marks a procedure with no script" "$chunks" '`Wizard: none`'
has "chunks.md keeps checks with the agent" "$chunks" 'it never polls, waits on or verifies anything an agent can read'
has "chunks.md re-applies the bar after a trim" "$chunks" 'Trimming a wizard to its hands-only steps means applying the bar again'
has "chunks.md deletes a wizard that fails the bar" "$chunks" 'one that no longer clears it is deleted'
has "chunks.md stops the night writing from the label alone" "$chunks" 'a `procedure:` label alone never earns one'
lacks "chunks.md no longer writes a wizard on every mid-build park" "$chunks" 'writes its wizard before moving on'

has "the skill asks whether a script is needed" "$skill" '^## Does it need a script\?$'
has "the skill says needing hands is not enough" "$skill" '"Needs hands" is not enough'
has "the skill has the rough test" "$skill" 'five lines or fewer, with nothing to capture, get no wizard'
has "the skill bans polling and verifying" "$skill" 'never verifies what an agent can read'
has "the skill keeps the one check on a typed secret" "$skill" 'a secret the person just typed'
has "the skill skips steps that are already done" "$skill" 'leaves out every step that is already done'
has "the skill re-applies the test after a trim" "$skill" 'apply this test again\. If it fails, delete the wizard'
has "the skill's process applies the test after the cut" "$skill" 'Apply \*\*Does it need a script\?\*\* to what is left'
has "the skill's description turns away short procedures" "$skill" '^description: .*for a short procedure the person already knows'

has "the night applies the bar before writing a wizard" "$wiz" '\*\*Apply the bar before writing anything\*\*'
has "the night never writes from the label alone" "$wiz" 'a `procedure:` label alone never earns a wizard'
has "the night marks a short procedure Wizard: none" "$wiz" 'comment `Wizard: none` on the issue with the hands steps under it'
has "the night writes only wizards that clear the bar" "$wiz" 'For each procedure that clears the bar, write the wizard'
has "a short procedure's ask carries the hands steps" "$factory" 'for a procedure below the wizard bar, the hands steps themselves'
lacks "the night no longer assumes a wizard for every procedure" "$factory" 'has written its wizard when the step is a procedure\. When'

has "packets no longer promises every procedure a wizard" "$packets" '`/factory` writes it a wizard only when it is long or unfamiliar enough to need a script'
has "the packet template no longer promises every procedure a wizard" "$packet" 'it gets a wizard script only when it is long or unfamiliar enough to need one'
has "the manual says a short procedure gets no script" "$manual" 'A short procedure you already know'
has "the decision log records D-045" "$decisions" '^## D-045: A procedure gets a wizard only when it needs a script$'

# D-046: a wizard is handed over only once it is on the person's machine
has "the skill has the hand-off section" "$skill" '^## Hand over only what is on their machine$'
has "the skill merges before the hand-off" "$skill" 'Never hand over a wizard that lives only on a branch or in a worktree'
has "the skill checks the file in the main checkout" "$skill" 'test -f <main checkout>/scripts/wizards/<file>.sh'
has "the skill hands over the full command" "$skill" 'cd ~/Developer/<repo> && bash scripts/wizards/<file>.sh'
has "the skill runs from the default branch when the folder cannot move" "$skill" 'bash <\(git show origin/<default>:scripts/wizards/<file>.sh\)'
has "chunks.md hands over only a wizard on the machine" "$chunks" 'hands a wizard over only once it is on the person.s machine'
has "the night checks the main checkout before the Wizard: line" "$wiz" 'Only then comment the PR URL and `Wizard: bash scripts/wizards/<file>.sh`'
has "the night prompt gives the full command" "$factory" 'Run `cd ~/Developer/<repo> && bash scripts/wizards/<file>.sh`'
lacks "the night prompt no longer says only 'from the repo root'" "$factory" 'scripts/wizards/<file>.sh` from the repo root'
has "the decision log records D-046" "$decisions" '^## D-046: A wizard is handed over only once it is on Zack.s machine$'

# D-055: a wizard is written at shift close, for a step the run reached and could not do
lacks "the night has no up-front wizard step" "$factory" '^## Step 3b|Write the morning wizards'
lacks "nothing waits on a wizard step before the shift" "$factory" 'Step 3b|Run after the wizards|before any queue chunk or wizard starts'
has "Step 5 writes the wizards, before the asks are filed" "$step5" '^2b\. \*\*Write the wizards \(D-055\)\.\*\*'
has "a wizard only for a step the run reached and could not do" "$wiz" 'only for a step this run reached and could not do'
has "the agent first does everything before the step" "$wiz" 'first do everything before it that an agent can'
has "the stages left are listed and classed" "$wiz" 'list the stages left and class each one `hands` or `agent`'
has "a wizard needs at least one hands stage" "$wiz" 'only when at least one stage needs hands'
has "the wizard holds only the hands stages" "$wiz" 'The wizard holds only the `hands` stages'
has "a single hands step is a line in the ask" "$wiz" 'A single hands step is always below the bar: it is a line in the ask'
has "a before build step is handled the night it is next in line" "$wiz" 'on the night it is next in line with nothing else blocking it, not the night it was labeled'
has "the human-step pass waits for a before build issue to be next in line" "$factory" 'its `Human step:` is `before build` and nothing else blocks it'
has "the ask refreshes once its wizard is written" "$wiz" 'refresh its `human_step` ask'
has "the ledger's wizards rows record the stages cut and why" "$factory" '"wizards": \[\{ "issue": "[^"]*", "file": [^}]*"stages_cut": \[\{ "stage": "[^"]*", "why": "[^"]*" \}\] \}\]'
has "each wizards row records the stages cut and why" "$wiz" 'with the stages cut and why'
has "a close skips an issue that already has a Wizard: line" "$wiz" 'Skip an issue whose description or comments already carry a `Wizard:` line'
has "a before build issue counts only with nothing else blocking it" "$wiz" 'with nothing else blocking it \(KTD4: it would pass Step 2.s first query but for its gate\)'
has "KTD4 defines nothing else blocking as the first query but for the gate" "$factory" 'it would pass Step 2.s first query but for its gate: `spec-ready`, not started, not `ops`'
has "a step reached but not written is a pending row" "$wiz" 'gets a `wizards` row with `file` `pending`, so a later close picks it up'
has "a later close picks up a step an earlier run reached" "$wiz" 'any open `gate:human` issue an earlier run parked, or merged with its `after merge` step left, whose `human_step` ask is still open'
lacks "the close never applies a migration" "$wiz" 'an apply a standing approval covers\.'
has "an apply waits for Step 6" "$wiz" 'it waits for Step 6 like every apply'
has "commands after the hands step wait for his Done" "$wiz" 'Commands that come after the hands step wait for his Done'
has "the close checks the clock before each wizard" "$wiz" 'checking the clock before each one'
has "later upserts keep the wizard's Run step" "$wiz" 'every later upsert build the runbook from the issue.s `Wizard:` line'
lacks "the manual no longer writes wizards at the start of the night" "$manual" 'at the start of each night'
has "chunks.md: a factory builder leaves the wizard to Step 5" "$chunks" 'A `/factory` builder that parks on a procedure lists the hands steps in its park comment, and the wizard waits for Step 5'
has "the night lints each wizard before its PR" "$wiz" 'run the skill.s lint on it before the PR: read each stage it fails, cut the ones that are agent work'
has "wizards land before the docs PR" "$step5" 'Wizards are the one exception: they land earlier, in item 2b.s PR'
lacks "chunks.md no longer writes wizards at the start of the night" "$chunks" 'at the start of each night'
has "chunks.md writes a wizard only at shift close" "$chunks" '`/factory` writes a wizard only at shift close \(Step 5\), for a step the run reached and could not do'
has "chunks.md calls procedure: a forecast that writes nothing" "$chunks" 'The `procedure:` label is a forecast that writes nothing'
has "the packet template calls procedure: a forecast that writes nothing" "$packet" 'the label is a forecast that writes nothing'
has "packets calls procedure: a forecast that writes nothing" "$packets" 'the label is a forecast that writes nothing'
has "the decision log records D-055" "$decisions" '^## D-055: A wizard is written at shift close, for a step the run reached$'

if [[ "$FAILS" -gt 0 ]]; then
  printf '\n%s failed\n' "$FAILS"
  exit 1
fi
printf '\nall passed\n'
