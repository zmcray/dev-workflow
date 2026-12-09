#!/usr/bin/env bash
# shellcheck disable=SC2034  # a lint fixture: the lint reads it as text, nothing runs it
# Lint fixture: hands stages whose words look like agent work. A typed-secret check with a hint
# shown only on failure, a checkbox on a vendor screen, an OAuth code in a query parameter, a
# Stripe statement descriptor, a setting on the phone. The lint must pass every stage.
TOTAL_STAGES=7
banner "Edge cases"

stage "Verify the token you typed"
say "Checking the token you just typed against the project."
warn "The role is missing on the project; check the writer migration is applied."
note "If the PR is not merged yet, stop here and come back later."
ask_secret WRITER_TOKEN "Paste the token again:"

stage "Vercel: deploy hook"
open_url "https://vercel.com/dashboard"
step "Check the Deploy box and click Done."
pause

stage "Google: sign-in code"
open_url "https://accounts.example.com/o/oauth2/auth"
step "After you approve, copy the code query parameter from the address bar."
ask OAUTH_CODE "Paste the code:"

stage "Stripe: statement descriptor"
open_url "https://dashboard.stripe.com/settings/public"
step "Type the statement descriptor your customers will see, then click Save."
pause

stage "iPhone: Developer Mode"
step "On the phone, open Settings, Privacy and Security, Developer Mode."
confirm "On your iPhone, is the Developer Mode setting on?" || exit 0

stage "Claude app: paste the launcher"
step "Open a new chat in the Claude app on your phone and paste this launcher:"
cat <<'LAUNCH'
Check the PR is merged, then run the SQL query in the runbook and tell me what it returns.
LAUNCH
pause

stage "Sign in to the vendor CLI"
say "This replaces scripts/wizards/old-vendor-login.sh."
step "Run: vendor login, and approve it in the browser. To redo it later: bash scripts/wizards/pass-hands-edge.sh"
pause

finish
