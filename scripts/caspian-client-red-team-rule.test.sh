#!/bin/bash
#
# Doc guards for Caspian's Red Team on client work (D-044): a brief that comes from a client folder,
# or carries client material, never goes to Codex (OpenAI) unless that client's folder guide lists
# OpenAI as an approved provider. Non-client work still prefers Codex for a different model.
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

cmd=$(cat "$ROOT/commands/caspian.md")
lenses=$(cat "$ROOT/caspian/lenses.md")
decisions=$(cat "$ROOT/factory/DECISIONS.md")

# both NAME REGEX: the rule must read the same way in the command and in the briefs file
both() {
  has "caspian.md: $1" "$cmd" "$2"
  has "lenses.md: $1" "$lenses" "$2"
}

both "client work never goes to Codex" 'lient work never goes to Codex'
both "a 10_Clients folder under McRayDrive counts as client work" '~/McRayDrive/Work/10_Clients/'
both "a 10_Clients folder under Documents counts as client work" '~/Documents/Work/10_Clients/'
both "client material in the brief counts as client work" 'a client.s name, people, quotes, prices, process details or data'
both "anonymizing does not make it non-client work" '[Aa]nonymiz'
both "unsure counts as client work" '[Uu]nsure counts as client work'
both "client work runs on a fresh Claude subagent" 'fresh Claude subagent'
both "Codex only when the client guide approves OpenAI" 'lists OpenAI as an approved AI provider'
both "the approval lives in the client's folder guide" '10_Clients/<client>/AGENTS\.md'
both "non-client work still prefers Codex" '[Pp]refer Codex'

has "caspian.md: the run says in one line when it skipped Codex" "$cmd" '`Red Team: client work, so it ran on a fresh Claude subagent instead of Codex\.`'
has "caspian.md: no listing means not approved" "$cmd" 'No listing means not approved'
has "caspian.md: the Eng review and other hand-offs follow the same test" "$cmd" 'same test covers the Eng review and any other hand-off'
has "caspian.md: client work runs Caspian only in Claude Code" "$cmd" 'run Caspian on client work only in Claude Code'
lacks "caspian.md: the unconditional prefer-Codex line is gone" "$cmd" 'Prefer Codex for the Red Team so'
has "lenses.md: the Eng review follows the same model rule" "$lenses" '^### Eng review .*same model rule as the Red Team'
has "the decision log records D-044" "$decisions" '^## D-044: Caspian.s Red Team never sends client work to Codex'

if [[ "$FAILS" -gt 0 ]]; then
  printf '\n%s failed\n' "$FAILS"
  exit 1
fi
printf '\nall passed\n'
