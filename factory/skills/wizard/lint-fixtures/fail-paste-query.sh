#!/usr/bin/env bash
# shellcheck disable=SC2034  # a lint fixture: the lint reads it as text, nothing runs it
# Lint fixture: stages 2 and 3 hand the person a query to paste and read back (stage 3 never says
# "query": the pasted text is SQL). The lint must fail both.
TOTAL_STAGES=3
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

stage "Check the count"
say "Open the database page, run this, and tell me what it returns:"
cat <<'SQL'
select count(*) from pulse.items;
SQL
pause

finish
