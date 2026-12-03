#!/bin/bash
#
# Doc guards for the apply batch (D-047): /factory Step 6 lands its whole line of migration PRs in
# one merge, after every apply, and never pushes after an apply. Merging chunk by chunk stops after
# the first PR where the default branch must be up to date before a merge.
# D-050 adds the one exception: when the default branch moves after an apply, the batch stops
# applying and may catch up the PR it is merging.
# Also who may run it by day (D-049): a day session, for class-approved migrations only.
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

factory=$(cat "$ROOT/commands/factory.md")
build=$(cat "$ROOT/rules/build.md")
chunks=$(cat "$ROOT/rules/chunks.md")
decisions=$(cat "$ROOT/factory/DECISIONS.md")
# Step 6 alone, so a phrase elsewhere in the command cannot satisfy a guard
step6=$(awk '/^## Step 6: The apply batch$/{on=1} /^## Morning check$/{on=0} on' "$ROOT/commands/factory.md")

has "Step 6 is still a section of the factory command" "$step6" '^## Step 6: The apply batch$'
has "the line lands in one merge, after every apply" "$step6" '^\*\*The line lands in one merge, after every apply \(D-047\)\.\*\*'
has "the line takes in what earlier nights left" "$step6" 'First the rows earlier nights left \(the ledgers of the last 14 days, oldest first\), then tonight.s'
has "a parked, draft, done or canceled chunk is never in the line" "$step6" 'its PR is open and not a draft; its issue is not Done or Canceled and has no `gate:human`'
has "a chunk is in the line only with its parent" "$step6" 'the chunk it is stacked on \(`stacked_on`\) is either merged or in the line itself'
has "the restack never carries a chunk that left the line" "$step6" 'Never carry a commit of a chunk that is not in the line\.'
has "a chunk is made one commit only after a clean rebase" "$step6" 'After a rebase has finished cleanly, never before, make the chunk one commit'
has "a force-push never overwrites a newer commit" "$step6" '--force-with-lease=<branch>:<the head this batch last saw there>'
has "only the lowest red PR is at fault" "$step6" 'only the lowest PR whose run failed'
has "the red PR is drafted so no later line takes it" "$step6" 'draft the PR, so no later line takes it until it is fixed'
has "the PRs above a red one stay open" "$step6" 'the PRs above it stay open'
has "each restack records the base it used" "$step6" 'comment `Line base: <below new tip>` on the PR'
has "a chunk.s own commits are found from that record" "$step6" 'the newest `Line base:` comment on its PR that is still an ancestor of its branch'
has "a batch restacks a bounded number of times" "$step6" 'A batch restacks at most three times in all, item 3.s included'
has "the approval checks come before any push" "$step6" '^1\. \*\*Pick the line\. No push yet\.\*\*'
has "the repo must take a merge commit before anything is applied" "$step6" 'merge commits are allowed \(`gh api repos/<owner>/<repo> --jq \.allow_merge_commit` is `true`\) and the default branch does not require linear history'
has "a repo that cannot take the merge gets no apply" "$step6" 'the batch does not run and nothing is applied'
has "Zack's approval is checked by md5" "$step6" 'each migration file.s md5 against the one his approval named'
has "a class approval re-runs the classifier on the PR's bytes" "$step6" 'migration-class\.mjs <each migration file>'
has "every push happens before the first apply" "$step6" '^2\. \*\*Restack\.\*\* Pushes after an apply are refused \(below\), so every push happens now\.'
has "each chunk stays one commit" "$step6" 'so one `git revert` still undoes one chunk after the merge'
has "the bytes are checked again at the pushed head" "$step6" 'Each migration file.s md5 at the pushed head equals the one from item 1'
has "the top PR is green and up to date before the first apply" "$step6" 'mergeStateStatus` reads `CLEAN`, or `UNSTABLE` when the only red check is one that is not required'
has "an unknown merge state is read again, never guessed" "$step6" 'on `UNKNOWN`, read again after a few seconds'
has "a blocked state with no failed check is waited on" "$step6" '`BLOCKED` with no failed check means the required check has not reported yet, so wait and read again'
has "the required check is read by its own conclusion" "$step6" 'read the required check.s own conclusion on each head commit'
has "after an apply, a PR that is no longer ready stops the applies" "$step6" 'Apply nothing more, never restack, and go to item 5 with the part that is proven'
has "a state that is only late is read again before the applies stop" "$step6" 'Not ready after one this batch made \(`UNKNOWN`, and `BLOCKED` with no failed check, are read again first; `BEHIND` means the default branch has moved, `DIRTY` that what arrived there conflicts\)'
has "a line already applied still lands when the default branch keeps moving" "$step6" 'One case still lands: when only the third cannot hold, because the default branch keeps moving, the part of the line whose migrations are already in'
has "after a step-down the merged PRs are the ones at or below the merge" "$step6" 'confirm each PR at or below the one that merged reads `MERGED`'
has "only a landed chunk.s issue hears PR merged" "$step6" 'comment "PR merged" on each landed chunk.s issue'
lacks "the old stop on a moved default branch is gone" "$step6" 'end the batch here, without trying item 5'
has "proof comments wait for the merge so applies run back to back" "$step6" 'post them as a comment on that chunk.s own PR after the merge \(item 5\), or when the batch ends without one'
has "a day session only merges a line that is already applied" "$step6" 'A day session may land sooner a line whose migrations are all already in: it restacks, waits for green and merges, with no apply\.'
has "a day session may run the whole batch for class-approved migrations" "$step6" 'A day session may also run the whole batch, applies included, on a line whose every unapplied migration is class-approved \(D-049;'
has "a day session runs every item as written" "$step6" 'Standing approval decides who may apply by day\): items 1 to 5 as written\.'
has "a day line is the night.s rows or the session.s own PR" "$step6" 'Its line is the rows the nights left, or its own green migration PR and what is stacked on it, which has no ledger row\.'
has "by day anything not class-approved waits" "$step6" 'A chunk whose migration is not class-approved leaves a day line with every chunk stacked on it, and waits for the night or for Zack.s yes in the session\.'
lacks "the night-only sentence is gone from Step 6" "$step6" 'a class approval covers only this end-of-night batch'
lacks "the old day-session sentence is gone" "$step6" 'A day session that has made no apply may land them sooner'
has "the top PR adds no migration from outside the line" "$step6" 'with none from a chunk outside it'
has "nothing is applied until all three checks hold" "$step6" 'Do not apply until all three hold; when they cannot, stop before any apply\.'
has "the top PR is read again before each apply" "$step6" 'Before each apply, read the top PR.s `mergeStateStatus` again'
has "a failed apply is marked so no later line takes it" "$step6" 'Add `gate:human` to that chunk.s issue with a comment saying what failed'
has "a failed apply rewrites its follow-up" "$step6" 'refresh its `apply-migration` follow-up so its first step says what failed'
has "the apply stays byte-identical, with its checks" "$step6" 'apply the file byte-identical, run the post-apply checks'
has "a migration already in is never applied twice" "$step6" 'is never applied twice'
has "a failed apply stops the applies" "$step6" 'The first apply or check that fails stops the applies: nothing above it is applied\.'
has "the one merge is a merge commit" "$step6" '`gh pr merge <n> --merge`\. Always a merge commit here, never squash or rebase'
has "only a PR whose migrations are all in may merge" "$step6" 'whose migrations, its own and every one below it, are applied and proven'
has "no push after an apply" "$step6" '^Never push to a branch after an apply\.'
has "a refusal is never retried or routed around" "$step6" 'A refusal at any point ends the batch: never retry it or route around it\.'
has "a failed check still lets the proven part merge" "$step6" 'A failed check or apply ends the applies, and item 5 still merges the part that is proven\.'
has "what a batch leaves, and is not at fault, is picked up without a person" "$step6" 'What is left open and not at fault needs no person\.'
lacks "the chunk-by-chunk squash merge is gone" "$step6" '\(squash\), then the next chunk'
lacks "Step 6 no longer claims a stacked squash is always clean" "$factory" 'squash-merges cleanly'
has "the PR to merge is read before the merge" "$step6" 'Read its `mergeStateStatus` first; when it is ready \(item 3.s meaning\): `gh pr merge <n> --merge`'
has "a merge behind the default branch goes to the catch-up" "$step6" '\(it reads `BEHIND` or `DIRTY`, or GitHub rejects the merge for that reason\), the catch-up below decides what merges'
has "any other rejected merge is still a refusal" "$step6" 'A merge rejected for any other reason is a refusal like any other: no push, no second try\.'
lacks "the old ban on a branch update is gone" "$step6" 'no `gh pr update-branch`'
has "the catch-up is its own rule" "$step6" '^\*\*Catch-up \(D-050\)\.\*\*'
has "a catch-up is only for the PR being merged" "$step6" 'the batch may bring the PR item 5 is merging up to date, that PR only and one at a time: `gh pr update-branch <n>`'
has "a catch-up never rewrites, never pushes, never serves an apply" "$step6" 'Never with `--rebase`, which rewrites those commits, never a push from the shift.s own checkout, and never to apply more'
has "the bytes are checked again after a catch-up" "$step6" 'compare each migration file that PR holds with its md5 from item 1 once more \(bytes that differ end the batch\), then merge'
has "behind again is another catch-up, never a restack" "$step6" '`BEHIND` again: another catch-up, never item 3.s restack'
has "a PR that conflicts or goes red gives way to the one below" "$step6" 'does not land tonight: take the next PR down the line, which holds fewer chunks'
has "a failed catch-up drafts nothing" "$step6" 'Draft nothing on the way, because the fault may lie in what the default branch brought'
has "a refused catch-up is a refusal" "$step6" 'A catch-up the harness refuses is a refusal like any other\.'
has "catch-ups are bounded, and a conflict counts" "$step6" 'A batch runs `gh pr update-branch` at most three times in all, and a run that reports a conflict counts; with none left, or no PR left to try, the batch ends\.'
has "a catch-up is never the way a line lands" "$step6" 'It is the exception for a default branch that moved, never the way a line lands'
has "the restack finds merges of the default branch" "$step6" '`git rev-list --merges <the tip it sat on before>\.\.<branch>` prints them'
has "the restack carries only the chunk.s own commits, oldest first" "$step6" '`git rev-list --reverse --first-parent --no-merges <the tip it sat on before>\.\.<branch>`, oldest first; list them before moving the branch'
has "an own commit the default branch already has is skipped" "$step6" 'Skip a pick that comes out empty \(`git cherry-pick --skip`: the default branch already has it\)'
has "a catch-up changes one branch at a time" "$step6" 'it changes one PR.s branch at a time, on GitHub.s side, and deploys nothing'
has "a restack conflict is said on the PR and the issue" "$step6" '`git rebase --abort`, comment the conflict on its PR and its issue unless the last comment there already says so'
has "the catch-up is the one exception to no push" "$step6" '^Never push to a branch after an apply\. The catch-up above is the one exception'
has "a line no catch-up could land waits like a refused merge" "$step6" 'A line whose merge was refused, or that no catch-up could land, has its migrations applied and its PRs open\.'
has "only tonight.s line gets a fresh follow-up" "$factory" 'files one `apply-migration` follow-up per migration chunk in that line'
has "a chunk a failed apply marked keeps its warning" "$factory" 'it keeps the follow-up it has, so a chunk a failed apply marked \(Step 6 item 4\) keeps its warning'
has "close-out deletes the branches the merge left" "$factory" 'Step 6 leaves its line.s branches in place, because a branch delete is a push\.'
has "close-out never applies a migration for merged code" "$factory" 'is code without its schema: name it in the status update on a `Code without schema:` line, and never apply it from here'
has "the follow-up runbook never merges past a missing migration" "$factory" 'never merge a PR whose own migration, or one below it, is missing'
has "one chunk of a landed line is undone by its own commit" "$factory" 'revert that chunk.s one commit, because `gh pr revert` on the line.s merge would undo every chunk in it'
has "the unattended setup still names the merge allow rule" "$factory" '"Bash\(gh pr merge:\*\)"'
has "the unattended setup names the catch-up allow rule" "$factory" '"Bash\(gh pr update-branch:\*\)"'
has "an agent never adds its own allow rule" "$factory" 'Zack adds these lines himself: an agent never edits its own permission settings'
has "build.md names the apply line's merge" "$build" 'one merge commit for a `/factory` apply line'
has "a class-approved migration keeps its own PR" "$build" 'A class-approved migration still gets its own PR, and Step 6 re-runs the classifier on the PR.s bytes right before the apply\.'
has "a night run still never applies mid-shift" "$build" 'In a `/factory` run it applies only in the end-of-night batch, never mid-shift\.'
has "a day session may apply a class-approved migration" "$build" '\*\*By day too \(Zack, 2026-12-03, D-049\)\.\*\* A day session may apply a class-approved migration without asking\.'
has "by day the proof is the night.s" "$build" 'It runs `/factory` > Step 6 on the line, every item as written, with its other pushes done first'
has "the day allowance covers a class approval only" "$build" 'This covers a class approval only\. A plan approval keeps its own terms, and a migration with no standing approval still needs his yes in the session\.'
lacks "build.md no longer limits a class approval to the night" "$build" 'still applies only in the end-of-night batch'
has "chunks.md names the one exception to squash and rebase" "$chunks" 'the `/factory` apply batch lands a line of stacked PRs with one merge commit, after every apply'
has "the decision log records D-047" "$decisions" '^## D-047: The apply batch lands its whole line in one merge$'
has "the decision log records D-050" "$decisions" '^## D-050: After an apply, the batch may catch up the PR it is merging$'
has "chunks.md names the catch-up" "$chunks" 'After an apply the only change to a branch is a catch-up of the PR being merged'
has "the decision log records D-049" "$decisions" '^## D-049: A day session may apply a class-approved migration$'
has "D-047 points at D-049 for who may apply by day" "$decisions" 'replaced by D-049: a day session may apply a class-approved migration'

if [[ "$FAILS" -gt 0 ]]; then
  printf '\n%s failed\n' "$FAILS"
  exit 1
fi
printf '\nall passed\n'
