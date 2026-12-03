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

chunks=$(cat "$ROOT/rules/chunks.md")
skill=$(cat "$ROOT/factory/skills/wizard/SKILL.md")
factory=$(cat "$ROOT/commands/factory.md")
packets=$(cat "$ROOT/commands/packets.md")
packet=$(cat "$ROOT/factory/templates/build-packet.md")
manual=$(cat "$ROOT/factory/MANUAL.md")
decisions=$(cat "$ROOT/factory/DECISIONS.md")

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

has "the night applies the bar before writing a wizard" "$factory" '\*\*Apply the bar before writing anything\*\*'
has "the night never writes from the label alone" "$factory" 'a `procedure:` label alone never earns a wizard'
has "the night marks a short procedure Wizard: none" "$factory" 'comment `Wizard: none` on the issue with the hands steps under it'
has "the night writes only wizards that clear the bar" "$factory" 'For each procedure that clears the bar, write the wizard'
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
has "the night checks the main checkout before the Wizard: line" "$factory" 'Only then comment the PR URL and `Wizard: bash scripts/wizards/<file>.sh`'
has "the night prompt gives the full command" "$factory" 'Run `cd ~/Developer/<repo> && bash scripts/wizards/<file>.sh`'
lacks "the night prompt no longer says only 'from the repo root'" "$factory" 'scripts/wizards/<file>.sh` from the repo root'
has "the decision log records D-046" "$decisions" '^## D-046: A wizard is handed over only once it is on Zack.s machine$'

if [[ "$FAILS" -gt 0 ]]; then
  printf '\n%s failed\n' "$FAILS"
  exit 1
fi
printf '\nall passed\n'
