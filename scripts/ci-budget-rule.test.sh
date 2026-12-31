#!/bin/bash
#
# Doc guards for the CI budget rules: the full suite runs once a night, not per merge (D-052);
# docs ride together and a docs-only run bills one minute (D-053); related chunks land as one
# group PR by default (D-054); CI changes are measured and test selection is proved (D-058).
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
# has_fixed NAME TEXT STRING (literal match)
has_fixed() { if grep -Fq -- "$3" <<<"$2"; then ok "$1"; else fail "$1"; fi; }

ci=$(cat "$ROOT/rules/ci.md")
goal=$(cat "$ROOT/rules/goal-runs.md")
chunks=$(cat "$ROOT/rules/chunks.md")
build=$(cat "$ROOT/rules/build.md")
factory=$(cat "$ROOT/commands/factory.md")
packets=$(cat "$ROOT/commands/packets.md")
decisions=$(cat "$ROOT/factory/DECISIONS.md")

# D-052: nightly full suite
lacks "ci.md no longer runs a full suite per merged commit" "$ci" 'one run per merged commit'
lacks "ci.md no longer gives every merged commit its own full run" "$ci" 'every merged commit gets its own full run'
has "ci.md keeps test workflows off default-branch pushes" "$ci" 'Test workflows do not run on pushes to the default branch'
has "ci.md runs the full suite once a night" "$ci" 'Full suite once a night on the default branch \(D-052\)'
has "ci.md skips a commit already tested green" "$ci" 'ends the run when they match, so no commit is tested twice'
has "ci.md keeps deploys on push" "$ci" 'deploy-shaped jobs still run on the push that ships them'
has "goal-runs.md dispatches the full suite at the end of a run" "$goal" 'dispatches the default branch.s full suite once, after its last code merge'
has "goal-runs.md bisects up to 3 steps" "$goal" 'at most 3 steps \(8 merges\)'
has "factory dispatches the full suite in Step 5" "$factory" 'In Step 5, before the docs PR, when this run merged code: dispatch it on the default branch'
has "factory confirms a fix with a dispatched run" "$factory" 'Dispatch the full suite on the fix.s merge commit'
has "factory confirms a revert with a dispatched run" "$factory" 'dispatch the full suite on the revert.s merge commit'
has "factory reads an un-migrated repo as before" "$factory" 'still runs on every push \(its rollout has not landed\) is read as before'
lacks "factory no longer steps back only 2 commits" "$factory" 'Red: step back once more\. At most 2 steps\.'

# D-053: docs ride together, one-minute docs-only run
has_fixed "ci.md gives the gate its one allowed skip" "$ci" "if: \${{ always() && !(needs.classify.result == 'success' && needs.classify.outputs.docs_only == 'true') }}"
has "ci.md says a skipped job reports Success" "$ci" 'GitHub reports a job skipped by its own `if:` as Success'
has "ci.md keeps the paths ban" "$ci" 'never skip work with workflow-level `paths:`/`paths-ignore:` filters on a required check'
has "ci.md counts run ledgers as docs" "$ci" 'run ledgers \(`docs/factory/runs/\*\.json`\)'
has "ci.md counts wizards as docs" "$ci" 'wizards \(`scripts/wizards/`'
has "ci.md has classify write the reason" "$ci" 'The classify job writes the classification and its reason'
has "build.md makes docs ride together" "$build" 'Docs ride together \(D-053\)'
has "factory opens one docs PR a night" "$factory" 'Open one `docs:` PR with every doc the night wrote that no chunk PR carried \(D-053\)'
has "factory keeps wizards on main before the hand-over" "$factory" 'Wizards are the one exception'

# D-054: group by default
has "chunks.md groups related chunks by default" "$chunks" 'Group by default \(D-054\)'
has "chunks.md groups chunks with no chain" "$chunks" 'chunks from one plan, batch or area with no chain between them'
has "chunks.md still lands escalation chunks alone" "$chunks" 'A chunk ships in its own PR when it hits the escalation list'
has "chunks.md drops a stuck chunk from a no-chain group" "$chunks" 'comes off the branch before the merge'
lacks "chunks.md no longer limits groups to one chain" "$chunks" 'Consecutive chunks of one epic on one `blocked by` chain land together'
has "packets groups related chunks" "$packets" 'related chunks share a branch and a PR by default'
has "factory groups night-specced issues by area" "$factory" 'land as one group, up to 4 in order of priority'

# D-058: measure, select, pack, justify
has "ci.md measures cost and wait together" "$ci" 'Measure cost and wait together\.\*\* Such a PR states both numbers in its body, before the change'
has "ci.md names the script that prints both numbers" "$ci" 'scripts/ci-usage\.mjs <owner>/<repo>'
if [ -f "$ROOT/scripts/ci-usage.mjs" ]; then ok "the script ci.md names exists"; else fail "the script ci.md names exists"; fi
has "ci.md keeps private numbers out of this public repo" "$ci" 'private repo.s numbers go in its own PR or in Linear, never in this public repo'
has "ci.md replays past bugs through a selector" "$ci" 'replay at least 3 past bugs through it'
has "ci.md runs everything for an unmapped file" "$ci" 'A file it cannot map runs everything'
has "ci.md calls a selector that never narrows broken" "$ci" 'picked everything on every code PR for a week is broken'
has "ci.md fills a job before adding a shard" "$ci" 'add a shard only when each one spends more time testing than setting up'
has "ci.md asks a reason for large test additions" "$ci" 'more than 400 net new lines of test code says in its body'
has "ci.md never blocks a merge on test lines" "$ci" 'it never blocks a merge'
has "ci.md protects the only test of a behavior" "$ci" 'Never delete the only test that protects a behavior'

for d in 'D-052: The full suite runs once a night' 'D-053: Docs ride together' 'D-054: Related chunks land as one group PR' 'D-058: CI changes are measured'; do
  has "DECISIONS.md records ${d%%:*}" "$decisions" "^## $d"
done

if [ "$FAILS" -gt 0 ]; then printf '\n%s check(s) failed\n' "$FAILS"; exit 1; fi
printf '\nall checks passed\n'
