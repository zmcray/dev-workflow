#!/usr/bin/env bash
# shellcheck disable=SC2034  # a lint fixture: the lint reads it as text, nothing runs it
# Lint fixture: hands stages that carry warnings, a phone check and comments. None of these is
# agent work, so the lint must pass every stage.
TOTAL_STAGES=3
banner "Warnings and phone checks"

stage "Paste the service key"
open_url "https://dashboard.example.com/settings/api"
warn "Never run the SQL test on production. It is for a disposable database only."
say "Run no other statement against the project."
ask_secret SERVICE_KEY "Paste the service key:"
# Is the PR merged? (a comment: the lint ignores it)

stage "Check the connector on your phone"
step "Open the Claude app on your phone and send: use the Pulse connector's ping tool."
step "Tell me what it returns."
pause

stage "Open the settings page"
step "Once the PR is merged, open the page and sign in with the work account."
open_url "https://vendor.example.com/login"
step "If you need to set it up again later, run bash scripts/wizards/other-setup.sh after signing in here."
pause

finish
