#!/usr/bin/env bash
# shellcheck disable=SC2034  # a lint fixture: the lint reads it as text, nothing runs it
# Lint fixture: every stage needs the person's hands (a secret typed silently, a vendor screen,
# a sign-in, a consent screen), so the lint must pass it. Stage 4 points at this same wizard,
# which is not another wizard.
TOTAL_STAGES=4
banner "Vendor setup"

stage "Vendor: API key"
say "We'll grab the live key and store it for the app and CI."
open_url "https://dashboard.example.com/apikeys"
step "Click Reveal on the Secret key row, then copy it."
ask_secret VENDOR_SECRET "Paste the secret key:"
write_env VENDOR_SECRET "$VENDOR_SECRET"
set_secret VENDOR_SECRET "$VENDOR_SECRET"

stage "Sign in to the CLI"
step "Run vercel login in another terminal and finish the sign-in in the browser."
pause "Press Enter once the browser says you are signed in."

stage "Approve the connector"
open_url "https://claude.ai/settings/connectors"
step "Click Connect next to Pulse, then Allow on the consent screen."
confirm "Did the page say Connected?" || exit 0

stage "Note for later"
open_url "https://dashboard.example.com/apikeys"
step "To rotate the key, re-run this wizard: bash scripts/wizards/pass-hands.sh"
step "Then come back to chat. The agent checks the deploy and reports."

finish
