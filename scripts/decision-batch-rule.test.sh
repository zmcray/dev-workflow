#!/bin/bash
#
# Doc guards for batched decisions and the standing merge go-ahead (D-042, D-043): an agent decides
# what it safely can, asks for the rest in one reply, and never asks whether to merge a green PR in
# one of Zack's own workflow repos. The list of PRs that stay open lives in rules/build.md only.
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
goals=$(cat "$ROOT/rules/goal-runs.md")
decisions=$(cat "$ROOT/factory/DECISIONS.md")

has "the style has the decide-and-batch section" "$style" '^## Decide what you can, batch what you cannot$'
has "an easy-to-undo choice is made and reported, not asked" "$style" 'Make it and report it in one line'
has "the style lists what an agent never decides for him" "$style" '^- Never decide these for him: anything that passes the four-way test above'
has "the never-decide list covers the escalation list" "$style" 'auth, sessions, tokens, access rules or grants, migrations, deletion or export, payments, outbound fetch'
has "the never-decide list covers secrets, deploys and production data" "$style" 'a secret; a deploy; .*a change to production data'
has "every open decision goes in one reply" "$style" 'Put every open decision in this one reply, numbered'
has "no decision is held back for a later turn" "$style" 'Never hold a decision back to ask after he answers another'
has "one closing question settles the whole list" "$style" 'close with one question that settles all of them'
has "reco takes every recommendation" "$style" '"reco" takes every recommendation'
has "shipping is not a decision or an action" "$style" '^- Shipping is not a decision or an action for him in a repo of his'
has "shipping is his standing request only in his own workflow repos" "$style" 'in a repo of his that carries the workflow block'
has "any other repo asks before pushing or merging" "$style" 'In any other repo \(a client.s, a fork, someone else.s project\), ask before you push or merge\.'
has "the style says what to do while CI is still running" "$style" 'CI is still running, wait for it in the same turn'
has "the style never ends a slow-CI turn with a question" "$style" 'merge it at the start of his next message without being asked'
has "the style points at build.md for the PRs that stay open" "$style" 'rules/build\.md`, "Merge on green"'
lacks "the style keeps no second copy of the exception list" "$style" 'automerge'
has "build.md holds the one list of PRs that stay open" "$build" 'red or blocked CI, a repo.s own review fence, `"automerge": false`, a `before merge` human step, a migration waiting for its apply'
has "build.md limits the go-ahead to his own workflow repos" "$build" 'This go-ahead covers Zack.s own repos that carry this workflow block'
has "build.md says what to do while CI is still running" "$build" 'one blocking watch, never a loop of status calls'
has "goal-runs.md batches interactive confirmations" "$goals" 'all open questions in one message, each with a recommendation'
lacks "the old one-choice-per-reply wording is gone" "$style" 'One specific choice, options listed'
has "the readme points at the style for the decision rule" "$readme" '^## The "Decision needed" rule$'
lacks "the readme keeps no second copy of the never-decide list" "$readme" 'production data'
has "build.md makes merge on green a standing go-ahead in every session" "$build" 'This holds in every session, interactive ones included'
has "build.md says never to ask whether to merge" "$build" 'never end a turn asking whether to merge'
has "build.md lists the PRs that stay open for him" "$build" 'The only PRs left open for him are the ones a rule parks'
has "the decision log records D-042" "$decisions" '^## D-042: Decisions come in one batch, and merging a green PR is never one of them$'
has "the decision log records D-043" "$decisions" '^## D-043: The merge go-ahead holds only in Zack.s own workflow repos, and covers slow CI$'
lacks "D-042 no longer claims the never-decide list was unchanged" "$decisions" 'What an agent never decides alone is unchanged'

if [[ "$FAILS" -gt 0 ]]; then
  printf '\n%s failed\n' "$FAILS"
  exit 1
fi
printf '\nall passed\n'
