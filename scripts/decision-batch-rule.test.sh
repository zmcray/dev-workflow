#!/bin/bash
#
# Doc guards for batched decisions and the standing merge go-ahead (D-042): an agent decides
# what it safely can, asks for the rest in one reply, and never asks whether to merge a green PR.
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

style=$(cat "$ROOT/output-styles/exec-brief.md")
readme=$(cat "$ROOT/output-styles/README.md")
build=$(cat "$ROOT/rules/build.md")
decisions=$(cat "$ROOT/factory/DECISIONS.md")

has "the style has the decide-and-batch section" "$style" '^## Decide what you can, batch what you cannot$'
has "an easy-to-undo choice is made and reported, not asked" "$style" 'Make it and report it in one line'
has "the style lists what an agent never decides for him" "$style" '^- Never decide these for him: .*his name, money, a deletion, a change to production data'
has "every open decision goes in one reply" "$style" 'Put every open decision in this one reply, numbered'
has "no decision is held back for a later turn" "$style" 'Never hold a decision back to ask after he answers another'
has "one closing question settles the whole list" "$style" 'close with one question that settles all of them'
has "reco takes every recommendation" "$style" '"reco" takes every recommendation'
has "shipping is not a decision or an action" "$style" '^- Shipping is not a decision or an action for him\.'
has "the style names the merge exceptions" "$style" 'red or blocked CI, a PR a repo rule parks for his review, `"automerge": false`, a human step that comes before the merge'
lacks "the old one-choice-per-reply wording is gone" "$style" 'One specific choice, options listed'
has "the readme explains the decision rule" "$readme" '^## The "Decision needed" rule$'
has "build.md makes merge on green a standing go-ahead in every session" "$build" 'This holds in every session, interactive ones included'
has "build.md says never to ask whether to merge" "$build" 'never end a turn asking whether to merge'
has "build.md lists the PRs that stay open for him" "$build" 'The only PRs left open for him are the ones a rule parks'
has "the decision log records D-042" "$decisions" '^## D-042: Decisions come in one batch, and merging a green PR is never one of them$'

if [[ "$FAILS" -gt 0 ]]; then
  printf '\n%s failed\n' "$FAILS"
  exit 1
fi
printf '\nall passed\n'
