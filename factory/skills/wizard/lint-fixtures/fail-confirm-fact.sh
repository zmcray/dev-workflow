#!/usr/bin/env bash
# shellcheck disable=SC2034  # a lint fixture: the lint reads it as text, nothing runs it
# Lint fixture: stages 2 to 4 only ask the person to confirm a fact an agent can read
# (a PR merged, an issue Done, a setting on). The lint must fail each one and pass stage 1.
TOTAL_STAGES=4
banner "Routine setup"

stage "Create the routine"
open_url "https://claude.ai/code/routines"
step "Click New routine and paste the launcher from your clipboard."
pause "Press Enter when the routine is saved."

stage "Check the build PR"
confirm "Is PR #212 merged on main?" || exit 0

stage "Check the issue"
step "Make sure MCR-1234 is Done in Linear before you go on."
pause

stage "Check the schedule"
confirm "Is the routine's schedule setting on?" || exit 0

finish
