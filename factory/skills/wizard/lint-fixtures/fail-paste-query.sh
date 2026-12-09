#!/usr/bin/env bash
# shellcheck disable=SC2034  # a lint fixture: the lint reads it as text, nothing runs it
# Lint fixture: stage 2 hands the person a query to paste and read back. The lint must fail it.
TOTAL_STAGES=2
banner "Stamp check"

stage "Open the vendor dashboard"
open_url "https://dashboard.example.com/keys"
step "Click Reveal on the live key row, then copy it."
ask_secret VENDOR_KEY "Paste the key:"
write_env VENDOR_KEY "$VENDOR_KEY"

stage "Check the stamp row"
say "Paste this query into the mcray-os SQL editor and tell me what it returns:"
cat <<'SQL'
select stamp, updated_at from pulse.stamps where name = 'brief';
SQL
pause "Press Enter once you have the result."

finish
