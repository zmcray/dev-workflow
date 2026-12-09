#!/usr/bin/env bash
# shellcheck disable=SC2034  # a lint fixture: the lint reads it as text, nothing runs it
# Lint fixture: stage 2 only tells the person to run another wizard. The lint must fail it.
TOTAL_STAGES=2
banner "Token hand-off"

stage "Sign in to the vendor"
open_url "https://vendor.example.com/login"
step "Sign in with the work account."
pause

stage "Run the token wizard"
say "In another terminal at the repo root, run:"
say "bash scripts/wizards/other-token-setup.sh"
step "Follow its prompts, then come back here."
pause

finish
