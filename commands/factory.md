---
name: factory
description: The night shift. With no arguments, specs up to 10 small no-design `flow:ship` backlog issues itself, then drains everything spec-ready in this repo's Linear project overnight under a budget (stop time, 12-hour run limit), builds a `gate:human` chunk up to its person-only step and parks only that step (skipping a step that must come before the build), and leaves a run ledger plus a morning report. Wraps the harness's goal mode (Claude Code, Codex, or Cursor); the build rules stay in AGENTS.md and ~/Developer/dev-workflow/rules/. Use for "/factory", "run the factory", "start the night shift", "drain the queue". NOT for a single issue (/lfg) or a named objective (/goal <objective>).
argument-hint: "(none) | --dry-run | --check | --stop-at HH:MM | --max-hours N"
---

# Factory

`/packets` fills the queue during the day. `/factory` drains it at night and stops before you wake up. It adds exactly five things on top of `~/Developer/dev-workflow/rules/goal-runs.md`: a spec check that makes small `flow:ship` backlog issues build-ready (Step 1c), a queue read with no argument, a budget checked before every chunk, a ledger the morning can read, and a stored list of what the run needs from Zack (asks) that Pulse shows until he closes each one. Everything about how a chunk is built (chunk sweep, pull order, human parks, merge on green, session close, delegation by tier) is the existing goal-mode contract and is not restated here. If a build rule needs to change, change AGENTS.workflow.md or the rules/ file in dev-workflow, not this file.

Standing contract: **never ask the user anything.** Every would-be question is a one-line judgment call logged to the relevant Linear issue. The only exits are the four endings in `~/Developer/dev-workflow/factory/DISPATCH.md`: queue empty, budget stop, human park (per chunk, run continues), hard stop.

**One file, three harnesses.** Source lives in `~/Developer/dev-workflow/commands/factory.md` and `deploy-skills.sh` ships it to Claude Code (`~/.claude/commands/`) to Codex (`~/.agents/skills/factory/`), and to Cursor (`~/.cursor/skills/factory/`). Everything harness-specific is in **Running on each harness** at the bottom; the steps above it are the same everywhere. Edit the source, not a deployed copy (the skill sync captures an in-place edit and proposes it, but only a merge makes it real).

## Step 1: Resolve the repo and the budget

**Before anything: run on the approved skills (once per run).** Both Macs must start the night on the same merged version of `dev-workflow` (the factory docs live in its `factory/` folder), never on another Mac's unmerged edits (MCR-2353). This step only pulls: it never runs `sync-skills.sh`, never pushes, and never opens a pull request. Capturing and proposing this Mac's own edits is the daily skill sync's job (17:00 and at login), not the night shift's. Do this exactly once, and never again after re-reading:

- **(a)** In `~/Developer/dev-workflow`: note `HEAD`, run `git fetch origin main`, and if `git rev-list --count HEAD..origin/main` is non-zero and the checkout is on `main`, run `git merge --ff-only origin/main`. Never rebase, stash, reset or push here.
- **(b)** If `HEAD` moved, run `bash ~/Developer/dev-workflow/deploy-skills.sh` once. If it did not, skip it.
- **(c)** Anything in (a) or (b) that fails or is blocked for approval (not on `main`, a fast-forward refused by local edits or local commits, a deploy error): note it in one line under Notes in the status update, set `status` to `attention`, and carry on with what is installed. This step is never a stop, and the Preflight hard-stop rule below does not apply to it.
- **(d)** If `HEAD` changed during (a), re-read this command from disk once (Claude Code: `~/.claude/commands/factory.md`; Codex: `~/.agents/skills/factory/SKILL.md`; Cursor: `~/.cursor/skills/factory/SKILL.md`) and follow the new text from Step 1, skipping this paragraph.
- **(e)** Hold for the ledger: `"skills": { "dev_workflow": "<HEAD short sha>", "local_edits": <true|false>, "status": "<ok|attention>" }`, where `local_edits` is true when the checkout has changes not on `origin/main` (this Mac's own unmerged edits: allowed, named in one line under Notes).

0. **Preflight.** Before anything else, prove the run can finish without a person: a Linear tool answers (list one issue from the project), `gh auth status` passes, a trial `git fetch` does not stop for approval, and `df -g "$HOME"` shows at least 20 GB free (a full disk once reddened main with no log and read as flaky tests; under 20 GB is a hard stop before building, naming the free GB and pointing at `xcrun simctl delete unavailable`, and the morning report says why). Any failure is a hard stop now, with the missing piece named in one line. A shift that stalls at 2am on an approval prompt is worse than one that never starts. Record which harness is running as `lane` (`claude`, `codex`, or `cursor`), and this run's **`run_id`**: `<YYYY-MM-DD>-<lane>-<HHMM>`, the start date and time in ET (`2026-09-30-claude-2340`). The run_id names this run everywhere: the ledger, every ask it files, its sync marker, and `run:<run_id>` in the first line of its status update. Pulse matches it exactly, so never reformat it mid-run.
1. **Project.** Read `.linear-project.json` at the repo root (monorepo: the app's own file). No link file → stop and say to run `/zmcray-kickoff`. `"automerge": false` → stop; a factory run cannot leave PRs queued.
2. **Budget.** Merge, lowest to highest precedence: defaults from `~/Developer/dev-workflow/factory/DISPATCH.md` > Night budget → the `factory` key in `.linear-project.json` → flags on this invocation.

```json
"factory": { "stop_at": "06:00", "max_hours": 12, "concurrency": 1, "max_turns_per_chunk": 150, "max_canvases": 2, "max_specs": 10 }
```

   Two more keys in the same object are not part of the budget:
   - `"migration_approval": "class"` opts the repo into class approval for prod migrations: additive migrations only, decided by `node ~/Developer/dev-workflow/scripts/migration-class.mjs` on the SQL, never by the chunk's label (`~/Developer/dev-workflow/rules/build.md` > Standing approval). Absent, only plan approvals count.
   - `"check": { "url": "https://…", "start": "pnpm dev", "local_url": "http://localhost:3000", "sign_in": "none | test-user", "widths": [1280, 390] }` tells the **Morning check** where to look, and at which widths. Every field is optional; the section says what happens without them.

3. **Deadline math.** Two clocks, and whichever trips first ends the shift. There is no chunk cap: the night builds as many chunks as the clocks allow.
   - **Stop time.** `stop_at` is local time, tomorrow if it is already past. `last_dispatch = stop_at - 45 min`. No chunk starts after `last_dispatch`.
   - **Run limit.** `hour_limit = started_at + max_hours`. Once the run has been going `max_hours`, no new chunk starts; the chunk already in flight finishes and the shift closes.
   - Nothing is ever killed mid-PR. A leftover `max_chunks` key in a link file is retired and ignored.
4. **Asks check.** Run `test -x ~/.local/bin/factory-asks && ~/.local/bin/factory-asks check`. It prints the writer token's expiry, never the token. A missing helper, or exit 3 (token missing, expired or unreadable), is **not** a stop: hold the reason as the asks warning (see **Asks** below), queue tonight's helper calls in `asks_pending` instead of sending them, and go on. A renewal notice in its output goes in the status update.
5. **Baseline.** Fresh default branch, CI green on `main`, working tree clean. A red baseline at run start (nothing of this run's to revert) is **not** a stop: the night fixes it first. Note it, carry on through Step 3, and Step 3a repairs it before any queue chunk or wizard starts. Only a repair that fails is a hard stop (Step 3a item 5).

## Step 1b: Asks at run start

Before the queue, so the night knows what is already waiting on Zack and never files it twice. The rules (keys, runbooks, what closes) are in **Asks** below. In this order:

1. **Replay `asks_pending`.** Earlier ledgers in `docs/factory/runs/` (the last 7 days) may hold calls a run could not send. Move each entry out of its old ledger and send it again (`upsert` from the stored ask, `resolve` from its stored arguments). An entry that fails again with exit 2 or 3 goes into this run's `asks_pending`; exit 4 is dropped with a one-line note in this run's ledger. A queued `upsert` whose ask has `kind: check` is not sent at all: drop it with the ledger note `retired check dropped from asks_pending (MCR-2748)` and never re-send it as another kind. Entries are moved, never copied, so no call is sent twice.
2. **Read open asks.** `~/.local/bin/factory-asks open-all` prints the open asks of every project linked under `~/Developer`, one JSON row each (id, issue, kind, key, generation, trigger_pr, first seen, `project_id`, `link_file`). Keep them for the rest of the run. Only item 3 acts on another project's rows. On a non-zero exit that still printed rows, use those rows, name each project it could not list under Notes in the status update, and still record the sync marker: it is about this run's own writes.
3. **Resolve per R5, in every project.** Read each open ask's issue in Linear (state, labels, merged PRs) and close what the rules close, including every open `check` (checks are retired) and every ask an earlier run recorded as stale, with `~/.local/bin/factory-asks resolve <ask_id> <the ask's own project_id> <run_id> "<why, one line>"`. That covers every project with an open ask, not only tonight's, so a project with no run keeps no dead ask; name each ask resolved in another project on the `Sweep:` line. In another project a run only resolves: it never releases a migration park, upserts an ask or changes an issue there. Record any other ask of this project whose cause is gone in this run's `stale_asks` (R5 > **Stale asks**). Release any migration park of this project that a standing approval now covers (Step 4 > **Migrations go last** > Already-parked migrations).
4. **Upsert human steps, for actionable gates only.** For each open `gate:human` issue in the project whose person-only step can be done now (KTD4, below: parked at its step, built with its `after merge` step left, or `before build`), `~/.local/bin/factory-asks upsert` a `human_step` ask with key `gate`. An open ask for the same gate is refreshed, not duplicated, however old it is.
5. **In-progress sweep.** The queue only pulls unstarted issues, so a started issue with no live work stalls with no red signal. Read-only on Linear except two fixes (reset and close). A read-tier subagent can gather the rows; the fixes stay in the main thread. Get the remote branches once (`git ls-remote --heads origin`) and match issue IDs case-insensitively. For each issue's GitHub PR links (its attachments), read state, branch, title and commits with `gh pr view <url> --json state,headRefName,title,commits`. A PR whose branch, title and commit subjects all lack the issue's ID is a **docs PR** (it linked through its body; a later chunk in a group PR carries its ID in its commit, so it is not one). A **plan umbrella** is an issue whose title ends `(plan umbrella)`, or one that `blocks` one or more of its own chunks (its sub-issues). Its only PR is usually the plan's docs PR and no branch carries its ID, so it looks idle. It is not: Zack moves an umbrella to In Progress on purpose so it stops blocking its chunks (Step 2). Read each issue's title and `blocks` relations before the rules below.
   - **Reset (the first auto-fix).** Never a plan umbrella. In Progress, every linked PR is a docs PR, and no remote branch carries the ID: move it to Todo and comment `Factory sweep: reset to Todo. Only docs PR <url> linked it, with no branch for this issue, so nothing was building it.`
   - **Close merged work (the second auto-fix).** Never a plan umbrella. Not Done or Canceled, no `gate:human`, a merged PR whose branch, title or commit subjects carry its ID (a contributing word in that PR's body kept Linear from closing it), no open PR carrying its ID, and no remote branch with its ID other than that merged PR's head: move it to Done and comment `Factory sweep: closed. Its work merged in <PR url> and nothing else is open for it.` Any other merged-but-open row (an open PR or a live branch still carries its ID, or it has `gate:human`) is report only. A `gate:human` issue with an open `human_step` ask is not a row at all, here or under stale started: it is waiting on Zack's step, and Pulse already shows it. Once his Done removes `gate:human`, an `after merge` issue has nothing left open and this rule closes it.
   - **Stale started** (report only). Never a plan umbrella. In Progress or In Review, no open PR, no remote branch with its ID, not updated in 24 hours.
   - Never move anything else: it may be Zack's hand work. Stale-started and report-only merged-but-open rows go on the status update's `Sweep:` line and nowhere else on the night they are found: **no nightly follow-up**. A row whose issue has not been updated in 7 days goes into the **Weekly review** (item 6). Hold the result for the ledger's `sweep`. An open `other-stale-started` follow-up from before this rule is resolved with `folded into the weekly review`, and its still-stale issues go into item 6.
6. **Weekly review.** Build or refresh the project's weekly review per **Asks** > **Weekly review**: the sweep's week-old rows in one follow-up, instead of one row each.
7. **Close out applied rows.** An `awaiting-apply` row stays in its ledger after the apply batch or Zack has landed it, so old ledgers overstate what is waiting (on 2026-11-06 they listed 33 rows; all 33 PRs had merged and all 24 migration files behind them were in prod). For every `awaiting-apply` row in the ledgers of the last 14 days: when its PR is merged and its migration (if it has one) shows in `list_migrations` on the target project (matched by the file's name after the version prefix), set the row to `applied` and add `"applied_seen": "<run_id>"`. Change nothing else in the ledger. A row whose PR is still open, or whose migration is not in the list, stays `awaiting-apply`; Step 6 item 1 decides whether tonight's line takes it. An open PR whose head commit is already on the default branch (Step 6 merged the line above it and GitHub did not mark it) counts as merged: close it with a comment naming that merge. A merged PR whose migration is not in the list is code without its schema: name it in the status update on a `Code without schema:` line, and never apply it from here. When a row turns `applied` and its PR's head branch still exists, delete that branch: Step 6 leaves its line's branches in place, because a branch delete is a push. Commit the changed ledgers with tonight's docs PR.

With an asks warning from Step 1.4, send nothing: move every earlier `asks_pending` entry into this run's, and queue the resolves, human steps and weekly review you would have sent there too, so a renewed token catches up next run. Hold the counts (open at start, resolved, written); Step 3 writes them into the ledger.

## Step 1c: Spec check

Only `/packets` sets `spec-ready`, and only from a `/ce-plan` plan, so small `flow:ship` issues never reached the night although `flow:ship` needs no planning (`~/Developer/dev-workflow/rules/build.md` > Flow routing). This step writes their packet so the same night builds them (D-039). It is a defined step of the run, not improvised work (`~/Developer/dev-workflow/rules/goal-runs.md`). It runs on every lane, after Step 1b and before Step 2, so tonight's queue sees what it specced. It never files an ask and never stops the run.

1. **Candidates.** The project's issues with state type backlog or unstarted, `flow:ship`, and `design:none` or `design:tweak`; with no `gate:human`, `ops`, `deferred`, `needs-canvas`, `canvas:agent` or `spec-ready`; not in a milestone ending `: later`; no open `blocked by` (read as Step 2 reads it); and no `## Build packet` in the description (one with a packet but no `spec-ready` was held back on purpose by `/packets`). `sort:needs-answers` excludes it too, unless its newest `Night spec check` comment has a reply created after it: that is an answer, so read it again. `flow:standard` and `flow:design` are never candidates. Order: priority (Urgent > High > Medium > Low > none), then oldest first.
2. **Caps.** Stop once `max_specs` issues (default 10) are specced or 25 have been read, whichever comes first. The rest wait for the next night.
3. **Read each one.** The issue, its comments, and the code on the fresh default branch. When the description and a later comment disagree on scope, the newest comment from Zack or an approved trim wins; when it is unclear which holds, that is `needs-decision`. A read-tier subagent may gather the code and the git history; the call stays in the main thread. Then the first rule that fits decides:
   - `already-fixed`: the code already does what it asks (cite the file, commit or PR).
   - `obsolete`: what it names no longer exists, or another issue replaced it (cite it).
   - `other-repo`: the change, or the only check that proves it, lives outside this repo (a skill, a routine prompt, another project's code, a production query after a run). The night builds only this repo.
   - `waits-on`: the description or a comment says it waits for another open issue (`after <ID> lands`, `once <ID> ships`) with no `blocked by` link. Add the `blocked by` link (`~/Developer/dev-workflow/rules/linear.md` > Order is structure), comment, and add no `sort:needs-answers`: the blocker settles it, and the queue filters keep it out until then.
   - `escalation`: the change would touch the escalation list (auth, sessions, tokens, RLS or grants, migrations, deletion or export, payments, outbound fetch).
   - `needs-person`: a step needs a person (a secret, a device, a console, an outside party), or the description has a `Human gate:` line other than `none` though the issue lacks `gate:human`.
   - `not-build-work`: a standing or reused issue (a weekly review, a sweep report) or one that says it is not build work.
   - `vague` or `needs-decision`: 1 to 4 acceptance criteria, each with a machine check this repo's tests can run, cannot be written without guessing a product choice (which wording, which behaviour, which scope), or the issue itself leaves options open to weigh, or its sort card has an unanswered question. An engineering choice the issue does not raise is the night's to make when the repo already shows the pattern; name it in the packet's `Spec:` line.
   - `too-big`: over the chunk bar (`~/Developer/dev-workflow/factory/templates/build-packet.md` > Keep it a chunk), or it needs `tier:judgment` reasoning. Count source files: a test file for a source file in scope rides along free. Count every changed line, moved lines included: a large move or split is a `/packets` job.
   - Otherwise: **spec it.**
4. **Spec it.** Append a `## Build packet` to the description, below the issue's own text (never rewrite that text), in the house format (`~/Developer/dev-workflow/factory/templates/build-packet.md`): `Spec: night spec check <run_id>: from the issue as written`; acceptance criteria, each naming the test that proves it (for `design:tweak` the visible change may say `not eyeballed`, but at least one criterion has a machine check); `Artboard: n/a (no UI)`, or for `design:tweak` `Artboard: n/a (design:tweak: no mockup; the screen and the change are in the criteria)`; `File scope:`; `Out of scope:`; `Human gate: none`; `Human step: none`. Add `tier:mechanical` or `tier:moderate` (never `tier:judgment`) and `spec-ready`. Comment `Night spec check (<run_id>): specced from the issue as written. It builds in tonight's queue under the normal rules.`
5. **Skip it.** Change nothing but one comment and one label (a `waits-on` skip: the comment and the `blocked by` link instead): comment `Night spec check (<run_id>): not specced, <reason>. <why, one line, with the evidence or the exact question>.` and add `sort:needs-answers`, so the Planning board shows it and the next night does not read it again. Never close, cancel, re-label `flow:*` or move it, even when it is plainly fixed: closing is Zack's call.
6. **Hold for the ledger.** One `specced` row per issue read (Step 3): `{ "issue", "outcome": "specced | skipped", "tier", "reason", "why" }`.

Nothing downstream loosens for a specced issue: Step 2 queues it like any `spec-ready` chunk, and it builds under the normal rules (merge on green, one chunk per PR, an escalation-list diff still gets the `flow:design` review, Red main still reverts). Its item row adds `"night_specced": true`. `--dry-run` runs this step read-only: it reads and decides, writes nothing to Linear, and prints the `Spec check:` line with what it would spec. `--check` skips it.

## Step 2: Read the queue

Query the project's issues: `spec-ready`, state type not started/completed/canceled, not `ops`, no open `blocked by`, and either no `gate:human` or a `gate:human` whose step falls after the build and that is not built yet (**`gate:human` in the queue**, below). A `blocked by` that points at a plan umbrella (Step 1b item 5) is open only when the umbrella's state type is backlog or unstarted. An In Progress umbrella does not block its chunks: that is how Zack releases them. A `blocked by` that points at a chunk this run left `awaiting-apply` is not open either: the dependent builds stacked on it (Step 4 > **Migrations go last**). That holds only for tonight's own `awaiting-apply` rows; one left from an earlier night still blocks until its PR merges. Then drop any issue labeled `design:screens`, `design:journey`, or `design:product` that has no canvas link (a Linear attachment, or a `Canvas: <url>` or `Artboard: <url>` line in the description). That is the Spec gate (`~/Developer/dev-workflow/rules/design.md`): `spec-ready` without a canvas means someone skipped the design block, and the night never builds screens nobody drew. One exception: an issue whose build packet says `Artboard: n/a (no UI)` and whose `File scope:` names no screen, page, component, view or style path is mislabeled, not missing a canvas (chunks carry their own rung, `/packets` > Design gate). Swap its `design:*` for `design:none`, comment `Relabeled design:none: no-UI chunk (Artboard n/a, file scope <paths>).`, keep it in the queue and add `Relabeled <ID> design:none (no UI)` to the ledger `notes`. When the file scope does touch UI, it stays a `no-canvas` skip, and gets `needs-canvas` if it lacks it, so the second query below sees it. Also drop any `design:journey` or `design:product` issue carrying `canvas:agent`, even when it is labeled `spec-ready`, and report it as `canvas-draft`: an agent drew it, and choosing a direction is Zack's call. A `design:screens` issue carrying `canvas:agent` stays in the queue. On a lane that cannot read a Design artifact (Step 3c), a canvas link on `claude.ai/artifact/` counts as no canvas: `no-canvas`, and no `needs-canvas` is added. Order: priority (Urgent > High > Medium > Low), then wave from the parent plan's `## Chunks` table when the issue is a chunk, then oldest first.

**Second query: what the night can draw.** `needs-canvas` issues, state type not started/completed/canceled, not `ops`, not `deferred`, no open `blocked by`, and no `gate:human` unless its step falls after the build (the same reading as the first query). Group them by their `Brief:` line; an issue with no `Brief:` line takes its group from its sort card's Group line, or is a group of one. Rank groups by issues unblocked (the group's issues plus the open issues they block), most first. Step 3c draws from this list.

**`gate:human` in the queue.** Read the packet's `Human step:` line. `before merge` and `after merge` are eligible: the night builds the chunk and parks only the person's step (Step 4 > **Human step after the build**). `before build` is skipped as `gate:human (before build)`, and so is a chunk with nothing for the night to build (`Lands in: no PR`, or a `File scope:` of none): its human step is the whole chunk. A packet with no `Human step:` line (written before D-038) is read from its `Human gate:` wording: `before build` or `first` → `before build`; `after merge`, `after deploy` or `after release` → `after merge`; any other point after the code exists (`mid-build`, `before merge`, `before the apply`, `at release`) → `before merge`; no timing word at all → `before build`, since unsure stays off. Comment the reading once on the issue (`Factory: read the human step as <value> from the Human gate line (no Human step line).`) and add it to the ledger `notes`. **Not built yet** means: no open or merged PR carries its ID, no park comment, and no open `human_step` ask for it. One that is built is skipped as `gate:human (built, waiting on Zack)`: its step is Zack's now, and it never builds twice.

Run the **chunk sweep** first, exactly as `~/Developer/dev-workflow/rules/goal-runs.md` describes it, so plans written today are cut before the queue is read.

Print the shift plan once and start. No confirmation.

```
Factory: <project>. <E> eligible, no new chunk after <last_dispatch> or <hour_limit> (whichever is first), stop by <stop_at>.
Spec check: <n> specced (<IDs>), <s> skipped (<ID> <reason>, ...), <r> read of <c> candidates. (omit the line when there were no candidates)
Build then park: <IDs> (gate:human, step after the build) (omit the line at zero)
Skipped: <n> gate:human before build (<IDs>), <n> gate:human waiting on Zack (<IDs>), <n> ops, <n> blocked, <n> no-canvas (<IDs>), <n> canvas-draft (<IDs>).
Canvases to draw: <up to max_canvases group names, in order> (omit the line at zero)
Relabeled design:none (no UI): <IDs> (omit the line at zero)
Order: <IDs in order>.
```

`--dry-run` prints this and stops, and draws nothing. Its `Spec check:` line says what Step 1c would spec; nothing was written. `--check` runs only the **Morning check** pass (its section below) and stops. They are the only arguments that change behaviour beyond the budget.

## Step 3: Open the ledger

Write `docs/factory/runs/run-YYYY-MM-DD.json` in the repo (create the directory; it is committed with the morning docs PR, never with a chunk PR). If that file already exists (another lane or a rerun the same day), write `docs/factory/runs/<lane>-<HHMM>-YYYY-MM-DD.json` instead (file names keep the date at the end; the `run_id` value itself is unchanged): never overwrite an earlier run's ledger.

```json
{
  "run_id": "2026-09-23-claude-2340",
  "project": "Pulse",
  "lane": "claude",
  "started_at": "2026-09-23T23:40:00-04:00",
  "budget": { "stop_at": "06:00", "last_dispatch": "05:15", "max_hours": 12, "hour_limit": "11:40", "concurrency": 1 },
  "eligible": ["MCR-1710", "MCR-1711"],
  "skipped": [{ "issue": "MCR-1714", "reason": "gate:human (before build)" }, { "issue": "MCR-1716", "reason": "no-canvas" }],
  "items": [],
  "specced": [{ "issue": "MCR-1730", "outcome": "specced", "tier": "mechanical", "reason": null, "why": null }, { "issue": "MCR-1731", "outcome": "skipped", "tier": null, "reason": "already-fixed", "why": "settings copy already reads 'Sync now' since PR #212" }],
  "canvases": [{ "group": "Circuit workout screens", "brief": "docs/design/briefs/circuit-workout-screens-2026-09-23.md", "issues": ["MCR-1720"], "rung": "design:screens", "url": "https://claude.ai/artifact/…", "outcome": "build | draft | failed", "reason": null }],
  "asks": { "open_at_start": 0, "resolved": 0, "written": 0, "synced": false, "warning": null },
  "asks_pending": [],
  "checklist": [],
  "stale_asks": [{ "ask_id": "<uuid from factory-asks open>", "issue": "MCR-1705", "key": "unblock-dependency", "why": "one line" }],
  "not_eyeballed": [{ "issue": "MCR-1710", "criterion": "Week card matches the canvas at phone width", "pr": "https://github.com/...", "check": { "status": "checked-by-agent | flagged | cannot-check", "run_id": "2026-09-23-claude-2340", "at": "...", "url": "<page checked>", "screenshots": "<Linear comment URL>", "note": "one line", "bug": "MCR-1731" } }],
  "sweep": { "reset": ["MCR-1720"], "closed": [{ "issue": "MCR-1698", "pr": "https://github.com/..." }], "stale_started": ["MCR-1702"], "merged_open": [{ "issue": "MCR-1699", "pr": "https://github.com/..." }] },
  "weekly_review": { "week": "2026-W42", "action": "inserted | refreshed | none", "issues": ["MCR-1702", "MCR-1714"] },
  "reverts": 0,
  "stopped_at": null,
  "stop_reason": null,
  "stop_detail": null
}
```

`stop_detail` is one line naming which hard stop fired (`red baseline`, `red main: infra`, `red main: no single suspect`, `red main: revert did not fix`, `red main: second revert`, `unmergeable PR #<n>`, ...), or null. `asks.warning` is one line (`token expired on 2026-12-29`, `helper missing`, `server unreachable`) or null. Each `asks_pending` entry is a call that did not go through: `{ "op": "upsert", "ask": { ...the ask file... } }` or `{ "op": "resolve", "args": ["<ask_id>", "<project_id>", "<run_id>", "<note>"] }`. `stale_asks` holds the open asks this run found stale but left open, for the next run to close (R5 > **Stale asks**).

Every item row is written **when the chunk starts** and updated when it ends, so a dead session still leaves a readable file:

```json
{ "issue": "MCR-1710", "tier": "moderate", "model": "opus", "started_at": "...", "ended_at": "...",
  "status": "done | interrupted | parked | awaiting-apply | applied | skipped-budget | skipped-conflict | failed | reverted",
  "pr": "https://github.com/...", "turns": 0, "retries": 0, "note": "one line" }
```

A stacked chunk's row adds `"stacked_on": "<the issue its branch was cut from>"`. A chunk Step 1c specced tonight adds `"night_specced": true`. A Step 3a repair row adds `"kind": "baseline-fix"`. A chunk that ends any other way than `done` keeps a row: `failed` when its own gate is still red after the retry, `reverted` when it merged and then broke the default branch (the row adds `"revert_pr"` and `"bug"`; see **Red main**). Never drop a row or leave it `interrupted` when the cause is known.

## Step 3a: Repair a red baseline

Only when Step 1 item 5 found the default branch red. Fixing it is the night's first job: nothing from the queue builds on a red baseline, and Step 3b waits too.

1. **Infrastructure first.** As in **Red main** item 1: reduce the failing jobs' logs to their errors. Only runner, simulator or infrastructure errors: re-run the failed jobs once. Green: the baseline is fixed, note it and go on. Still red with the same signature: hard stop (`red baseline: infra`) and file an infra Bug in `Platform: hardening`, as Red main does.
2. **File the break.** Reuse the open `Platform: hardening` Bug for this break (an open `restore-baseline` follow-up names it), or file one under the issue creation contract (`~/Developer/dev-workflow/rules/linear.md`): High priority, `flow:ship`, `tier:moderate`, `spec-ready`. It lists the failing tests (name and first error line each), the full-suite run link, and every merge since the last green full-suite run. Give it a ledger row, written at start like any chunk, with `"kind": "baseline-fix"`.
3. **Fix it as a chunk.** Build the fix with the normal builder for its `tier:*` (one retry, one tier up), on the Bug's `gitBranchName`, in its own PR, merged on green. The builder gets the failing tests and the merge window. Fix the cause. The AGENTS.md core Never list holds: never weaken, skip or mock a failing assertion. A test that is truly flaky may be quarantined with its own Linear issue, which counts as a fix. When the first attempt fails and exactly one merge in the window is the clear cause, the retry may revert that merge instead, the way **Red main** items 3 and 4 do (revert PR naming no issue ID, Bug filed, original issue reopened and blocked by it).
4. **Confirm.** Wait for the full-suite run on the fix's merge commit. Green: resolve the Bug's open `restore-baseline` follow-up (`~/.local/bin/factory-asks resolve`, reason `baseline fixed in <PR>`), mark the row `done`, and start Step 3b and the shift. Red on a new failure: one more pass of items 2 and 3, at most two fix PRs a night.
5. **When the repair fails.** Hard stop with `stop_detail: "red baseline: repair failed"` when two fix PRs did not turn it green, or when the fix needs something the night cannot do: a person, a prod migration, or a product call (a test whose expectation changed on purpose is a `decide-scope`, never a test edit). Mark the row `failed`, write the ledger with nothing eligible, and go to Step 5, which files a `restore-baseline` follow-up on the Bug with what was tried. That night's docs PR cannot merge on a red `main`: leave it open and say so in the status update.

## Step 3b: Write the morning wizards

Before the first chunk, so the human batch is ready even on a short night. Find the project's open `gate:human` issues whose human step is a **procedure** (`~/Developer/dev-workflow/rules/chunks.md` > Wizards for human procedures) and that have no `Wizard:` line in the description or comments. A `Human gate:` line without a `procedure:`, `judgment:` or `approval:` prefix is classified from its wording; unsure means judgment, no wizard. An approval never gets a wizard, and neither does a `procedure:` line whose only step is authorizing an apply (D-040). **Apply the bar before writing anything** (`chunks.md` > Wizards for human procedures, D-045): a `procedure:` label alone never earns a wizard. One is written only for a procedure that is long or unfamiliar: a secret to type silently, several vendor screens to walk, or a value to capture and write somewhere. For a procedure below the bar (hands steps that fit in five lines or fewer, nothing to capture), write no script: comment `Wizard: none` on the issue with the hands steps under it, so the next night skips it, and those steps become the runbook of its ask (Step 4 > Human step after the build). Highest priority first, at most 5 wizards a night; the rest wait for tomorrow.

For each procedure that clears the bar, write the wizard with the `wizard` skill (unattended rules in `~/Developer/dev-workflow/rules/chunks.md`), all of them in one `chore:` PR that names no issue ID anywhere (branch, title, commit subjects or body: the AGENTS.md core, Never list), so no issue is started by it. Merge on green. Then fast-forward the repo's main checkout when it is on the default branch with a clean tree, and check each file with `test -f` there (`wizard` skill > Hand over only what is on their machine). Only then comment the PR URL and `Wizard: bash scripts/wizards/<file>.sh` on each issue with the stage list. A main checkout that cannot be fast-forwarded is left alone; the ask's prompt then gives the run-from-the-default-branch command from that section. Record `"wizards": [{ "issue", "file" }]` in the ledger. A red wizard PR is not a hard stop: close it, note it in the ledger, and start the shift.

## Step 3c: Draw the missing canvases

A missing canvas is the only thing holding these issues back, so the night draws it. Run after the wizards and before the shift. Draw at most `max_canvases` groups (default 2) from Step 2's list, checking the clock before each one. It never files an ask and never stops the run.

**Which lanes draw.** Only `claude`: it drew and read a Design artifact unattended in the 2026-10-31 test (plan `docs/plans/design-queue-agent-canvas-2026-10-31.md` > Unit 0). `codex` cannot read one, and `cursor` is untested. On those lanes, draw nothing and record each group's issues as a `no-canvas` skip, reason `lane cannot draw`.

**Per group:**
1. **Brief.** No `Brief:` line → write the brief (`~/Developer/dev-workflow/rules/design.md` > Design brief) and add the `Brief:` line to each issue. It is committed with the morning docs PR.
2. **Draw** per `~/Developer/dev-workflow/commands/canvas.md` > Drawing, in a subagent, naming the repo's `DESIGN.md` in its prompt so it does not use the account's default design system.
3. **Label** each issue in the group by this table, then add a ledger row to `canvases`:

| Issue | After drawing | `outcome` |
|---|---|---|
| `design:screens`, packet finished | Add the `Canvas:` / `Artboard:` link and `canvas:agent`, clear `needs-canvas`, add `spec-ready`. Step 4's next query picks it up tonight | `build` |
| `design:journey` or `design:product`, packet finished | Add the link and `canvas:agent`, clear `needs-canvas`, no `spec-ready`. Draw directions on the key screen, without picking one | `draft` |
| Any rung, no plan yet | Add the link and `canvas:agent`, clear `needs-canvas`. It shows as Draft to review, then Ready to plan. No build | `draft` |

A packet is finished when the description has a `## Build packet` with acceptance criteria and a `File scope:` line that is not `to be set by /packets`.

**If drawing fails:** the issue keeps `needs-canvas`, the group's `canvases` row is `failed` with the reason, each issue is a `no-canvas` skip with that reason, and the run moves on to the next group.

## Step 4: The shift

Arm the harness's goal mode (see **Running on each harness**) with this condition and let it drive:

> Goal: drain the factory queue for <project> under the budget in `docs/factory/runs/run-<date>.json`. Before starting any chunk: re-read the ledger, stop if the clock is past `last_dispatch` or past `hour_limit`, run the Red main check, re-query Linear for the next eligible issue (the board may have changed). Build each chunk per `~/Developer/dev-workflow/rules/goal-runs.md`. Update the ledger row at start and end of every chunk. Ending conditions are queue empty, deadline, run limit, or hard stop; write `stop_reason` and finish with Step 5.

The budget check happens **between chunks, never inside one**. A chunk that is running at `stop_at` or `hour_limit` finishes; it is the 45-minute margin's job to make the `stop_at` case rare. The run limit has no margin: at `hour_limit` the in-flight chunk completes and nothing new starts.

Per-chunk delegation follows DISPATCH.md: the builder gets the model (or reasoning setting) in the running harness's column for the chunk's `tier:*`, and `max_turns_per_chunk` as its turn cap. Two failed attempts on one chunk (one tier up on the retry) mark its row `failed`, post the comment, close or draft its PR, and move on, skipping chunks that depend on it or share its files. A failed chunk never merged, so it is never a hard stop; a merged chunk that breaks `main` is handled by **Red main**.

`concurrency` above 1 is reserved for the wave dispatcher (one worktree subagent per chunk in a wave, merges still one at a time). Until that lands, set it to 1 and the run is sequential.

**Migrations go last.** A prod migration apply can make the harness refuse every action after it (on Claude Code the auto-mode classifier did exactly this on 2026-10-07 and 2026-10-08, ending both nights after one chunk). So an apply never happens mid-shift. Holding the apply must not hold the work behind it, so its dependents keep building, stacked on it:
- **What counts.** Only a migration to a deployed database, as `~/Developer/dev-workflow/rules/build.md` > Discipline (Migrations reach prod separately from code) defines it. A local or disposable database (a SQLite cache rebuilt from committed files, an upgrade the app runs on itself at start) has no apply step: build it, merge on green and unblock its dependents like any other chunk. Never park it, never mark it `awaiting-apply`.
- A chunk whose migration is covered by a standing approval (a plan approval, or a class approval in a repo that opted in, where `migration-class.mjs` prints `additive` for every migration file in the PR: `~/Developer/dev-workflow/rules/build.md` > Standing approval) builds to a green, non-draft PR and stops there: no apply, no merge. Its ledger row ends `awaiting-apply` and adds `"approval": "plan" | "class"`. The shift moves on to the next eligible chunk. This includes a repair or Bug issue filed outside any plan: when its migration is in the class, it never parks for an authorization ask.
- **Stack the dependents.** A dependent of an `awaiting-apply` chunk is eligible (Step 2). Cut its branch from the tip of its blocker's branch, not from the default branch, and open its PR against the default branch, so CI tests the blocker and the dependent together. The PR body starts `Stacked on #<blocker PR>: merge after it.` It builds to green and stops there like its blocker: no merge, row `awaiting-apply` with `stacked_on`. Its own dependents stack on it in turn, so a whole chain can build behind one migration in one night. A stacked chunk keeps its own PR, never a group PR: Step 6 lands the whole line in one merge, and each PR in it closes as merged. A stacked chunk with its own migration gets its own apply, in line order, in Step 6.
- **A stack breaks like any other chain.** A stacked chunk still red after its retry is `failed`, and the chunks stacked on it are skipped. Its parent is unaffected.
- A migration with no standing approval still parks as `gate:human`, as before, and its dependents stay blocked. Several such parks in one night share **one** ask, not one each: a `follow_up` with key `other-approve-migrations`, hung on the first parked issue. Its runbook has one step per parked PR (up to 7; the 8th step points at the status update), and each issue's own `human_step` waits until Zack closes that batch ask (KTD4). No wizard: the batch ask is an approval (D-040). Its runbook names each PR, its exact grants or gated statements, each migration file's md5 and the read-only preflight, and its last step says that Done approves them all. On Zack's yes in a session, the agent applies, checks and merges right away (Step 6, with the approved chunks as the line); on his Done in Pulse, the next run releases the parks (Already-parked migrations).
- **Already-parked migrations.** At Step 1b, an open `gate:human` issue parked only for a migration authorization, whose draft PR's migration is now covered by a standing approval, is released: remove `gate:human`, comment `Factory: migration covered by a standing approval (<plan | class>, rules/build.md); applying in the end-of-night batch.`, and resolve its `human_step` with that reason. Rebuild its PR to green that night as an `awaiting-apply` chunk. A park whose approval ask (`other-approve-migrations`, or the issue's own `human_step`) Zack closed with Done since the last run is released the same way, with `"approval": "zack"` and the reason `approved by Zack in Pulse`: his Done is the approval. Only when each migration file's md5 still matches the one the ask named; changed bytes file a fresh approval ask instead.
- **A chunk's own human step is never covered.** When a `gate:human` chunk's step is the apply itself (its packet names the authorization), no standing approval covers it, even where `migration-class.mjs` prints `additive`: it parks as above, and only Zack's own yes releases it (Already-parked migrations), never a standing approval.
- The applies and the one merge of the line run in Step 6, after the shift is closed.

**Human step after the build.** A `gate:human` chunk whose `Human step:` is `before merge` or `after merge` (Step 2) is built like any other chunk, and nothing loosens: it lands alone in its own PR, never merges red, an escalation-list diff (auth, sessions, tokens, RLS or grants, migrations, deletion or export, payments, outbound fetch) keeps its `flow:design` review, a migration follows **Migrations go last** above, and Step 3b has written its wizard when the step is a procedure that clears the wizard bar. When the build reaches the step:
- **`before merge`.** Leave the green PR open as a draft (`gh pr ready --undo`), unmerged. Comment `Factory: built to the human step. PR <url> is green and waits on: <the step>.` The ledger row ends `parked` with `"human_step": "before merge"`. Its dependents stay blocked. A migration with no standing approval is this case, and its ask waits on the `other-approve-migrations` batch ask as above.
- **`after merge`.** Merge on green, as every chunk does. The merge's commits close the issue in Linear, so move it straight to In Review: it stays open and keeps `gate:human`. Comment `Factory: merged <url>. Left for Zack: <the step>. This issue stays open until it is done.` The ledger row ends `done` with `"human_step": "after merge"`. Its dependents stay blocked until Zack's step closes it.
- **File the ask now**, not at Step 5: upsert the issue's `human_step` (key `gate`) the moment the row ends, so it is in Pulse the next morning even if the session dies. Its `ask` is one line naming the step. Its runbook says exactly what Zack does, one step each, never "see the issue": for a procedure with a wizard, run it (the `wizard` field and a step `Run: bash scripts/wizards/<file>.sh`); for a procedure below the wizard bar, the hands steps themselves, one per step, and never a check the agent can run; for a judgment, the decision with its options, recommended first; for an approval, what he is approving (the PR, the exact grants or gated statements, each migration file's md5, the read-only preflight) and a last step `Press Done to approve: the next run applies, checks and merges it (or say yes in a session to have it done now)`; then, for a `before merge` procedure or judgment, `Mark PR <url> ready and merge it on green`. `done_when` names the observable result (`the grants are applied and PR <url> is merged`, `signed in on the phone and the sync shows today's rows`). His Done in Pulse removes `gate:human`.
- **The sweep never closes it early.** Step 1b item 5 still skips every `gate:human` issue, so it stays open until Zack's step is done.

## Red main

Run between chunks (the Step 4 pre-chunk check) and once more in Step 5 before the docs PR. Read the default branch's newest completed full-suite run (`gh run list --branch <default> --workflow <full suite> --limit 5`; a haiku subagent reduces it). Green, or this run has merged nothing yet: carry on. Red after this run merged something: do this, in order.

1. **Infrastructure first.** Reduce the failing jobs' logs to their errors. Only runner, simulator or infrastructure errors (a launch failure, `Busy`, a timeout with no assertion failure): re-run the failed jobs once (`gh run rerun <id> --failed`). Still red with the same signature: hard stop (`red main: infra`), file a Bug in `Platform: hardening` with the signature and run links, no revert. Green on the re-run: carry on.
2. **Find the breaking merge.** The window is every merge to the default branch since the last green full-suite run. Exactly one merge in it, and this run made it: that is the suspect. Several merges (runs coalesced by concurrency): run the full suite on the commit before the newest merge in the window (push a `bisect/<run_id>` branch at that commit, `gh workflow run <full suite> --ref bisect/<run_id>`, delete the branch after). Green there: the newest merge is the suspect. Red: step back once more. At most 2 steps. Still ambiguous, or the suspect is a merge this run did not make: do not revert; repair it as Step 3a items 2 to 5 do (fix chunks, at most two a night across Step 3a and here), and hard stop (`red main: no single suspect`) only when that repair fails.
3. **Revert through a PR.** Never push to the default branch. Branch `revert/<run_id>-<n>` from it, `git revert --no-commit` the suspect's commits (all of them for a group PR, newest first), and commit `revert: undo #<PR> after red <default branch>`. `gh pr revert <PR> --title ... --body ...` does the same, except for a chunk an apply line landed (Step 6): revert that chunk's one commit, because `gh pr revert` on the line's merge would undo every chunk in it. The branch, title, commit subject and body name **no issue ID** (the AGENTS.md core, Never list): a linked revert PR would close the issue it is about to reopen. Merge it on green like any other PR.
4. **File and reopen.** File a Bug in the original issue's `<Epic>: hardening` milestone, not `spec-ready`: the failing tests (name and first error line each), the full-suite run link, the suspect PR and the revert PR. Reopen the original issue to Todo, keep `spec-ready`, and add `blocked by` the Bug, so no run rebuilds it until the break is understood. Comment there: `Factory: reverted in <revert PR> after <default branch> went red on <tests>. Blocked by <Bug>.` Set its ledger row to `reverted` with `revert_pr` and `bug`, and add 1 to `reverts`.
5. **Continue.** Go on with the queue, but merge nothing else until the full-suite run on the revert commit is green. Red there: hard stop (`red main: revert did not fix`).
6. **Cap.** When `reverts` reaches 2, merge that revert and then hard stop (`red main: second revert`): two breaks in one night means something systemic.

Every red-main hard stop also files the `restore-baseline` follow-up in Step 5. In Step 5, a full-suite run still in progress for the night's last merge is not waited on: name it in the status update. The one exception is a run that decides the hard stop itself (an infra re-run, a re-run attempt, the confirm run on a fix or revert): wait up to 20 minutes for it before filing. Green means the break is gone: no follow-up, and the ledger row says so.

**One ask per incident.** A Bug carries at most one follow-up a night. When a reverted chunk and a hard stop hang on the same Bug (the second-revert cap, a revert that did not fix), file only `restore-baseline`, and put the recovery of the reverted chunk in its runbook as the last steps. `other-reverted` is for a revert whose Bug carries nothing else that night.

## Step 5: Close the shift

1. Write `stopped_at` and `stop_reason` (`queue-empty | deadline | hour-limit | budget | hard-stop`) to the ledger.
2. **Sort the merged issues' acceptance criteria. None of them becomes a check: the morning list holds only what Zack must do for work to keep moving (MCR-2748).** Go through every merged issue's acceptance criteria. Each one lands in exactly one place:
   - **Asserted by a merged test:** dropped. CI verified it.
   - **How a screen looks or behaves, not asserted by a test** (UI, layout, "not screenshotted"): recorded in the ledger as `"not_eyeballed": [{ "issue", "criterion", "pr" }]`, then looked at by the agent in the **Morning check** (item 2a). Never a check ask.
2a. **Morning check.** Run the **Morning check** (its section below) on tonight's `not_eyeballed` rows. It marks each row `checked-by-agent`, `flagged` or `cannot-check`, files a Bug for each plain defect it flagged, and files at most one `other-morning-check` follow-up for the taste and cannot-check rows (item 3 sends it with the other follow-ups).
   - **A live-schema or prod read the builder could not run, or anything else noted "not run":** redo it now. If only Zack can do it, file an `other-<slug>` follow-up in item 3.
   - **A product question hiding in a criterion** (which behavior, which wording, which scope): a `decide-scope` follow-up in item 3 with the real question.
   Merged issues close to Done on merge (GitHub integration); a kick back reopens the issue. Per-issue merge comments keep the PR summary and judgment calls and end with one line: `Morning review: see the Factory <date> status update.`
3. **File the asks** (rules in **Asks** below), in this order:
   - **Follow-ups.** Upsert one `follow_up` per thing the night needs Zack to decide or do that is not a gate: a scope kick-back (`decide-scope`), a migration to apply (`apply-migration`), a red baseline or red-main hard stop (`restore-baseline`), a blocked dependency (`unblock-dependency`), a reverted chunk (`other-reverted`, on its Bug), anything else as `other-<slug>`, never one held as stale (R5 > **Stale asks**). Set `seen_again: true` when Step 1b found an earlier generation of the same key closed and the cause is back tonight.
   - **Human steps, second pass.** Run the Step 1b item 4 pass again, for issues parked tonight.
   - **Sync marker.** When no upsert or resolve tonight ended in exit 2 or 3, run `~/.local/bin/factory-asks record-sync <project_id> <run_id> <written>` and set `asks.synced: true`. `<written>` counts the upserts that came back `action=inserted` or `action=refreshed`; `unchanged` (an ask Zack already closed) is not written. When any of them ended in exit 2 or 3, skip the marker, queue those calls in the ledger's `asks_pending` (the next run replays them), and set `asks.warning`. A call dropped with exit 1 or 4 does not block the marker: its item goes in the Morning review (item 4) and the ledger notes why. Never record a marker for a run whose asks did not all land: Pulse reads the marker as "this run's list is complete".
4. Post **one project status update** in Linear (health per the run: on track for queue-empty or hour-limit, at risk for deadline with parks or for any revert, off track for hard stop):

```
Factory <date> (<lane>, run:<run_id>): <d> done, <f> failed, <r> reverted, <p> parked, stopped: <reason> at <time>.
Asks: <w> filed, <r> resolved, <o> open. (or) Asks not synced: <asks.warning>. The Morning review below is the record for this run.
Merged: MCR-… (PR), MCR-… (PR)
Specced: <n> by the night (MCR-…, MCR-…), <s> skipped (MCR-… <reason>, …) (from the ledger's `specced`; omit the line when nothing was read)
Checked by agent: <n> look right (MCR-…, MCR-…) (omit the line at zero)
Not eyeballed: MCR-… (looks wrong: <one line>, Bug MCR-…), MCR-… (cannot check: <reason>) (only the flagged and cannot-check rows; a Bug when one was filed; omit the line at zero)
Human batch: MCR-… — <one-line ask> (procedure: `Run: bash scripts/wizards/<file>.sh`, or `steps in the ask` when it has no wizard)
Canvases drawn: <group> → <url>: built on it MCR-… | draft waiting for Zack MCR-… | failed: <reason> (from the ledger's `canvases`; everything built on an agent canvas is named here; omit the line at zero)
Failed: MCR-… — <one line>
Reverted: MCR-… (PR → revert PR, Bug MCR-…: <failing tests>) (omit the line at zero)
Needs spec first: MCR-… → <the missing contract or prerequisite, one line> (a gap /packets or a planning session fills by day, not an ask; omit the line at zero)
Deferred decisions: MCR-… → <decision>: <wait | leave as is>, because <one line> (noted on the issue, not an ask; omit the line at zero)
Sweep: <r> reset to Todo (MCR-…), <c> closed as merged (MCR-…), <s> stale started (MCR-…), <m> merged but open (MCR-…), <a> asks resolved in other projects (<project>: MCR-… <key>) (omit the line when all five are zero)
Code without schema: MCR-… (PR …) (a merged PR whose migration is not in the database, Step 1b item 7; omit the line when there is none)
Weekly review: <n> items on MCR-… (filed | refreshed | resolved) (omit the line when nothing changed tonight)
Baseline: red at start on <tests>, fixed in <PR> (Bug MCR-…) (or: infra re-run turned it green; or: repair failed, see Bug MCR-…; omit the line when it started green)
Next: <first eligible issue left in the queue, or "queue empty: plan first">

## Morning review   build: <preview URL or main @ sha>
- [ ] MCR-… <title>: <what Zack must decide or do>
```

   **The Morning review section lists only follow-ups first filed tonight:** an upsert that came back `action=inserted`, one queued in `asks_pending` that was not open at Step 1b, or one dropped with exit 1 or 4. One checkbox line each, in the shape above. Human steps stay on the `Human batch:` line only: Pulse already lists `gate:human` issues, and a second line would show each one twice. A stale ask (R5 > **Stale asks**) is never listed. Nothing new → write `Morning review: nothing needs your eyes.` Write the same items to the ledger as `"checklist": [{ "issue", "title", "criterion" }]`. Keep the `Checked by agent:` and `Not eyeballed:` lines above the section heading, never inside them: Pulse reads every checkbox or issue bullet inside the section as a review item.

   **The first line starts `Factory <date> (<lane>, run:<run_id>)`**, exactly, and always carries all four counts, zeros included; a hard stop adds its `stop_detail` after the reason. The counts are ledger rows: `done` (merged and still in), `failed`, `reverted`, `parked`. Pulse keeps only updates that start with `Factory `, reads the date from that line, and matches `run:<run_id>` against the sync markers; a run id anywhere else counts as unsynced. Keep the `## Morning review` section even when the asks synced: it is the human-readable record and Pulse's fallback when they did not.
   **Times are ET (America/New_York), always.** Every time a human reads (status update, checklist, merge comments) is written in ET, e.g. `6:00 AM ET`, never UTC. Convert cron and workflow schedules (`10:00 UTC` → `6:00 AM ET` in EDT, `5:00 AM ET` in EST) using the date the reader will act on.
5. Open a `docs:` PR with the ledger file (and any earlier ledger whose `asks_pending` changed) and any archived plans, naming no issue ID anywhere (the AGENTS.md core, Never list), merge on green. It is the last PR of the night.
6. Close with one line: **"Factory done: <d> done, <f> failed, <r> reverted, <p> parked of <E>, stopped on <reason>. Morning batch: <p> issues, <w> with a wizard. Asks: <o> open (<synced | not synced: reason>)."**

When any row would be in tonight's line (Step 6 item 1: tonight's `awaiting-apply` rows and the ones earlier nights left), Step 5 also adds an `Apply batch: MCR-… (PR …) → stacked MCR-… (PR …), …` line to the status update (one line per stack, in line order), files one `apply-migration` follow-up per migration chunk in that line (runbook: confirm with `list_migrations` that this migration and every migration below it in its line is applied, then merge the highest PR of the line for which that holds, with a merge commit; never merge a PR whose own migration, or one below it, is missing), and then runs Step 6. A row that is not in the line gets neither: it keeps the follow-up it has, so a chunk a failed apply marked (Step 6 item 4) keeps its warning.

## Step 6: The apply batch

The night's last act, after the docs PR has merged. A **stack** is one migration chunk plus every chunk stacked on it, in build order. With more than one stack, oldest first, and they are handled as one **line**: each later stack sits on top of the one before, so every PR in the line holds its own chunk and every chunk below it.

**The line lands in one merge, after every apply (D-047).** Merging chunk by chunk does not work where the default branch must be up to date before a merge (strict branch protection, the default in `config/branch-protection.json`): the first merge leaves every other PR behind, bringing one up to date is a push, and pushes after an apply are refused (below). On 2026-12-03 that landed one migration PR of eight. A squashed chunk can also conflict with the chunk above it when both edit one file. One merge of the line's top PR has neither problem, and its green run tested exactly the tree that lands.

1. **Pick the line. No push yet.** A row is in the line only when all of these hold: its status is `awaiting-apply`; its PR is open and not a draft; its issue is not Done or Canceled and has no `gate:human`; and the chunk it is stacked on (`stacked_on`) is either merged or in the line itself. First the rows earlier nights left (the ledgers of the last 14 days, oldest first), then tonight's. Then check each migration chunk's approval, oldest first. A row with `"approval": "zack"`: each migration file's md5 against the one his approval named; on a mismatch, draft the PR and file a fresh approval ask. A row with `"approval": "class"`: re-run the class check on the exact file bytes in the PR, `node ~/Developer/dev-workflow/scripts/migration-class.mjs <each migration file>` (`~/Developer/dev-workflow/rules/build.md` > Standing approval); on exit 1 (gated) or 2 (unreadable), draft the PR, add `gate:human`, and file it in the `other-approve-migrations` batch ask. A chunk that fails its check leaves the line, and so does every chunk stacked on it; the rest of the line goes on. Write down each migration file's md5 and each PR's head commit.
2. **Restack.** Pushes after an apply are refused (below), so every push happens now. Build the line from the bottom: the first chunk goes on the fresh default branch, then each next chunk on the new tip of the one below it, carrying only that chunk's own commits (`git rebase --onto <below new tip> <the tip it sat on before> <branch>`). The tip it sat on before is the newest `Line base:` comment on its PR that is still an ancestor of its branch; with none, `git merge-base <branch> <its parent PR's head>` (the head item 1 wrote down, or a merged parent's last head), or for a chunk with no parent `git merge-base <branch> <default branch>`. Never carry a commit of a chunk that is not in the line. When a rebase conflicts, resolve it only outside migration files; if that is not clean, `git rebase --abort` and the chunk leaves the line with every chunk stacked on it. After a rebase has finished cleanly, never before, make the chunk one commit (`git reset --soft <below new tip>`, then one commit with the chunk's conventional subject and issue ID), so one `git revert` still undoes one chunk after the merge. Force-push each with `--force-with-lease=<branch>:<the head this batch last saw there>` (item 1's head the first time, the batch's own last push after that), so a commit someone else pushed is never overwritten; a push git rejects takes the chunk out of the line the same way. After each push, comment `Line base: <below new tip>` on the PR. Wait for every PR's run to finish. Every PR holds the chunks below it, so one bad chunk turns every PR above it red too: only the lowest PR whose run failed (after one re-run when the errors are only runner, simulator or infrastructure) is at fault. Handle it as a failed chunk: comment the failing check on its PR and its issue, and draft the PR, so no later line takes it until it is fixed. It leaves the line with every chunk stacked on it; the PRs above it stay open. Restack what is left without them and wait again. A batch restacks at most three times in all, item 3's included; after that it goes on with the part of the line below the lowest PR that is not green.
3. **Last look, before the first apply.** Three checks, while a push can still fix things. Each migration file's md5 at the pushed head equals the one from item 1: a rebase never changes those bytes, so a chunk whose bytes differ leaves the line (item 2's way). The migration files the line's top PR adds are exactly the line's, with none from a chunk outside it (`gh pr diff <n> --name-only`). And the top PR is **ready**: green and up to date with the default branch (`gh pr view <n> --json mergeStateStatus` reads `CLEAN`, or `UNSTABLE` when the only red check is one that is not required; on `UNKNOWN`, read again after a few seconds). When the default branch has moved (`BEHIND`), restack again (item 2, and its cap). Do not apply until all three hold; when they cannot, stop before any apply.
4. **Apply, in line order.** Before each apply, read the top PR's `mergeStateStatus` again. Not ready before the first apply: back to item 3. Not ready after one: the default branch has moved, so apply nothing more and go to item 5. For each migration chunk: run the pre-apply check, apply the file byte-identical, run the post-apply checks, compare `md5(array_to_string(statements, ''))` in `supabase_migrations.schema_migrations` with the file's md5, and post both, with the applied version, as a comment on that chunk's own PR. A migration that `list_migrations` already shows (matched by the file's name after the version prefix: an earlier batch applied it and its merge did not land) is never applied twice: run its post-apply checks and the md5 compare, then go on. The first apply or check that fails stops the applies: nothing above it is applied. Add `gate:human` to that chunk's issue with a comment saying what failed, and refresh its `apply-migration` follow-up so its first step says what failed and that its PR does not merge until that is cleared. No later line takes it, or anything stacked on it, until someone has looked.
5. **One merge.** Merge the highest PR in the line whose migrations, its own and every one below it, are applied and proven: `gh pr merge <n> --merge`. Always a merge commit here, never squash or rebase: it puts the tested commits themselves on the default branch, so GitHub marks every PR below it as merged too. Squash and rebase write new commits, which would leave those PRs open. Then confirm each PR at or below it reads `MERGED` (`gh pr view <n> --json state`), comment "PR merged" on each chunk's issue, and resolve each landed migration chunk's `apply-migration` follow-up. One that still reads open after a few minutes gets a comment naming the merge commit and is left alone: Step 1b item 7 closes it out on the next run. When GitHub rejects the merge (the default branch moved after the last check), that is a refusal like any other: no `gh pr update-branch`, no push, no second try.

Nothing else merges to the default branch during Step 6, and Step 6 deletes no branch: Step 1b item 7 does that on the next run.

Never push to a branch after an apply. The file keeps its build-time name: the PR comment's applied version and matching md5 tie it to the shared history, so there is no rename commit. On Claude Code, the auto-mode classifier reads any push after a prod apply as a production deploy and refuses it. The merge needs the allow rule in **Running on each harness**.

A refusal at any point ends the batch: never retry it or route around it. A failed check or apply ends the applies, and item 5 still merges the part that is proven. Either is a normal ending, not a hard stop, and needs no clean-up: the status update and the follow-ups already say what is still pending. What is left open and not at fault needs no person. A PR above the merge is behind the default branch only by the merge commit. A line whose merge was refused has its migrations applied and its PRs open. Both are `awaiting-apply` rows with an open PR, so the next shift's line starts with them (item 1) and item 4 skips an apply that is already in. A day session that has made no apply may land them sooner, the same way.

## Morning check

Merged UI work that no test asserts used to wait for Zack's eye (14 items on 2026-11-06). The agent looks first. It runs in Step 5 item 2a on tonight's rows, and alone with `/factory --check`, the short morning pass. Approved by Zack on 2026-11-06 (D-033); it files Bugs since 2026-11-19 (D-036). Build sessions outside the factory run the same per-row steps 1 to 6 after each merge that changes a screen, and record them on the issue instead of a ledger (`~/Developer/dev-workflow/rules/build.md` > Agent check after merge, D-041).

**`--check` mode.** Run Step 1 items 0, 1 and 4 (preflight, project, asks check), then this section over every `not_eyeballed` row with no `check` in the ledgers of the last 7 days (all lanes and file names), then stop: write each result back into the ledger it came from, file the one ask, and open the `docs:` PR with the changed ledgers (Step 5 item 5's rules: no issue ID anywhere). No queue, no build, no status update. Close with one line: `Morning check: <c> look right, <f> flagged (Bugs: MCR-…; not filed: MCR-…), <x> cannot check. Ask: <filed | none>.`

**Budget.** At most 15 rows and 30 minutes a pass, oldest merge first; it may run past `stop_at`. Rows left over keep no `check` and wait for the next pass. One row is one issue and criterion; several criteria on one screen share one visit.

**Per row:**
1. **Browser.** Claude Code: the Compound Engineering `ce-test-browser` skill (agent-browser), or Playwright from the shell (`npx playwright screenshot`, or a short Playwright script). Codex and Cursor: Playwright from the shell, or the harness's own browser tool. No working browser on this lane: every row is `cannot-check`, note `no browser on this lane`.
2. **Where to look.** The build must contain the merge. In order:
   - the PR's own preview deployment (`gh api repos/<owner>/<repo>/deployments?sha=<PR head sha>`, then the newest successful status's `environment_url`): it is exactly that PR's code;
   - `check.url` from `.linear-project.json` (live or shared preview), once the deploy of the merge commit has finished (a successful deployment for the merge sha, or 15 minutes after the merge when the repo has no deployments API);
   - `check.start` run locally on the default branch at or after the merge, with the repo's own seed or fixture data, at `check.local_url`. Stop the server after the pass.
   A URL that answers with a sign-in the lane may not pass (step 4), such as a password-locked preview, is skipped: try the next one. `check.start` may be a mode that serves only test data with sign-in off on 127.0.0.1 (Pulse's `npm run dev:check`); that counts as the repo's own test setup, not a bypass. None of these: `cannot-check`, note `no URL`. Every URL behind a sign-in: `cannot-check`, note `needs sign-in`. A native iOS or macOS screen: `cannot-check`, note `native app: no browser check`.
3. **Which screen.** Find the route from the criterion and the PR diff (the pages, routes or components it touched). Not findable from the repo: `cannot-check`, note `screen not found`.
4. **Sign-in.** Never use a real account or a real password. When the page asks for sign-in, go on only with the repo's own test account (`check.sign_in: "test-user"`, values from its seed, fixture or example-config files) on a local or preview host. Otherwise `cannot-check`, note `needs sign-in`.
5. **Capture.** Screenshots at each width in `check.widths` (800 high); with none set, desktop 1280x800 and phone 390x844. Never open or flag a screen at a width the key leaves out. Add each state the criterion names that a click or two reaches (empty, error, open menu). At most 6 per row. Read the console for errors on that page.
6. **Compare.** Against the canvas when the issue has a `Canvas:` or `Artboard:` link the lane can read (Step 3c > Which lanes draw), and always against the criterion text. `checked-by-agent` only when every element the criterion or canvas names is there, in the right place, readable, with nothing cut off, overflowing or overlapping at any checked width, and no console error from that page. Any doubt is `flagged`, with one line on what looks wrong ("Approve button below the fold at phone width", "card shows 0 min, canvas shows the week's total").
7. **Record.** Upload the screenshots to the Linear issue and post one comment: `Agent check (<run_id>): looks right | looks wrong: <one line> | cannot check: <reason>. Criterion: <text>. Page: <url>.` with the images attached. Write the row's `check` in the ledger: `status`, `run_id`, `at`, `url` (the page), `screenshots` (that comment's URL), `note`, and `bug` when one was filed. When the upload fails, commit the PNGs under `docs/factory/checks/<run_id>/` with the docs PR and put that path in `screenshots`.

**A flagged row is objective or taste.**
- **Objective:** content cut off, hidden, overlapping or overflowing; a number in the wrong format; a console error from that page. Nothing else. Re-check it on the current default branch and search Linear for a duplicate; gone, or already filed: note it on the row and file nothing. Otherwise file one Bug per root cause (rows with one cause share it) under the issue creation contract (`~/Developer/dev-workflow/rules/linear.md`): the epic's `hardening` milestone, the screenshot, `Bug`, one `flow:*` label and a priority, and `spec-ready` only when the fix is obvious and every criterion names a test. The row stays out of the ask. After 5 Bugs in a pass, file no more: the rest are only listed on the `Not eyeballed:` line (`--check`: the closing line).
- **Taste:** every other flagged row, such as when the build and the canvas differ and nothing is broken. It goes to Zack in the one ask.

**The one ask.** Taste and cannot-check rows go to Zack together: one `follow_up` per pass, key `other-morning-check`, hung on the first taste row's issue (or the first cannot-check row's when there is none). Runbook: one step per row, taste first, up to 7 (the 8th points at the status update): `MCR-… <criterion, short>: looks wrong: <note>` with an `open` action to its screenshots comment, or `MCR-… <criterion, short>: cannot check (<reason>)` with an `open` action to the page or the PR. `done_when`: `each item is looked at; a real problem is filed as a Bug or its issue reopened`. No taste row and nothing uncheckable: no ask.

**On the status update.** A flagged or cannot-check row also goes on the `Not eyeballed:` line; a `checked-by-agent` row goes on the `Checked by agent:` line only. The agent never reopens an issue from its own check.

## Asks

Everything a run needs from Zack is also stored as an **ask**: a row in `os.factory_asks` on mcray-os. Pulse's Build tab shows each open ask until Zack closes it (Done, or Dismiss for follow-ups), whatever night filed it. Pulse, never the factory, tells Linear about a close. The factory reaches the table only through `~/.local/bin/factory-asks` (source `scripts/factory-asks.sh` in dev-workflow, installed by `deploy-skills.sh`), which reads the writer token from the Keychain and never prints it. Always call it by that full path: `~/.local/bin` may not be on the harness's PATH.

**Kinds.**
- `human_step`: the person-only step of a `gate:human` issue.
- `follow_up`: anything else the night needs Zack to decide or do.
- `check`: **retired (MCR-2748).** The schema keeps it for old rows; the helper refuses to file one. Step 1b resolves any that are still open.

**Is it an ask?** Only when work cannot keep moving without one of four things: **Zack's hands** on a physical device, **a secret or sign-in in his name**, **his money**, or **a product judgment only he can make**. Everything else is agent work.
- **Yes:** a vendor key or secret, an App Store or dashboard step, a prod migration no standing approval covers, a scope or naming decision, a red baseline the night could not fix, a blocked dependency, a chunk parked on a gate.
- **No, the agent looks first:** "layout matches the canvas", "not screenshotted". The **Morning check** opens the screen: a plain defect becomes a Bug, and only a taste difference or what it cannot open reaches Zack, in one `other-morning-check` follow-up.
- **No, the agent does it first:** sampling records, finding the authoritative source or contract in the repo or Linear, comparing options against the PRD. The factory does it, posts the result on the issue, then asks only for the decision left, as a `decide-scope` with its recommended answer first (`Recommended: <option>, because <one line>`). Nothing left to decide, or a recommended "wait" or "leave as is" with nothing blocked behind it: no ask. Note a deferred one on the issue and on the status update's `Deferred decisions:` line.
- **No, it is a spec gap:** a prerequisite nobody has packeted, or a contract the plan never settled. It goes on the status update's `Needs spec first:` line and stays out of the queue: /packets or a planning session fills it by day.
- **No, keep it:** disposable infrastructure the factory itself made (a verification stack, a test project, a preview environment) is kept by default. List it in the ledger notes. Deleting it is never an ask; Zack deletes it when he wants to.

**Every ask hangs on one Linear issue.** A human step hangs on its own issue; a follow-up on the issue it is about. A follow-up with no issue (a red baseline, a broken shared dependency) hangs on a Bug filed for the break in `Platform: hardening`, or on the open one already there for the same break.

**Keys (KTD2). Rule-based, never invented per run:**
- Human step: `gate`.
- Follow-up: a slug from this list, `decide-scope`, `apply-migration`, `restore-baseline`, `unblock-dependency`, `other-morning-check` (the Morning check's one ask per run), or `other-<slug>` (kebab-case, at most 30 characters, derived from the ask). The RPC validates the shape.

An ask's identity is its issue's UUID, kind and key. Filing it again refreshes the open row (text, steps, prompt, last seen). A closed ask never reopens; a new generation opens only for a human step whose last one was done or resolved, or a follow-up whose last one was done or resolved and that carries `seen_again: true`.

**Human steps for actionable gates only (KTD4).** File a `human_step` only when the step can be done now: the issue was parked at its step (a park comment or a draft PR), it merged with its `after merge` step left, or its `Human step:` is `before build`. A gate whose step falls after the build gets no ask while its chunk is unbuilt: the night builds it first (Step 2) and files the ask the moment the build lands (Step 4 > **Human step after the build**). Zack's Done on a human step removes `gate:human`: a parked draft PR is then his to merge or `/lfg`'s to finish, a `before build` issue goes back into the queue, and an `after merge` issue is closed by the next sweep. One more case is not actionable now, so it gets no ask:
- **Waiting on another ask.** The issue is `blocked by` an issue that has its own open `human_step`, or its step runs the same wizard as another open ask (one Attio setup feeding two issues). Only the first issue gets the ask; its runbook's last step names the issues it unblocks. The dependent's ask is filed the night after the first one closes. Parked migrations waiting on the `other-approve-migrations` batch ask are the same case.

**What closes an ask (R5).** The factory resolves, with a one-line reason:
- human steps and follow-ups whose issue is Done or Canceled;
- human steps whose issue no longer carries `gate:human`;
- every open check, with `retired: checks are no longer asks (MCR-2748)`. Before resolving one, read its text: a real product question is first filed as a `decide-scope` follow-up on the same issue;
- an `unblock-dependency` follow-up whose blocker is a plan umbrella (Step 1b item 5) that is now In Progress, Done or Canceled: the umbrella has released its chunks;
- an ask an earlier run recorded as stale (below), with `stale since <run_id>: <why>`;
- this project's `human_step` on a migration park that a standing approval now covers, or that Zack approved (Step 4 > **Migrations go last** > Already-parked migrations), with `migration covered by a standing approval` or `approved by Zack in Pulse`;
- this project's `other-weekly-review` follow-up whose every listed item is Done, Canceled or has its own open ask, with `every item is closed or has its own ask`;
- an open `other-stale-started` follow-up, with `folded into the weekly review`.

Nothing else closes an ask. Zack closes the rest in Pulse.

**Weekly review.** One follow-up per project per ET week (Monday to Sunday) holds the sweep's week-old rows, instead of one row each. Key `other-weekly-review`. It hangs on the open `Platform: hardening` Bug "Factory weekly review", filed once and reused. Step 1b item 6 builds it:
- **What goes in.** Only sweep rows: every stale-started or merged-but-open row whose issue has not been updated in 7 days. An ask stays its own row however old it is.
- **When.** Read `weekly_review` from the ledgers in `docs/factory/runs/` for the last 7 days. If the project's review is open, refresh it with tonight's new items; an item it already lists that is not a sweep row stays listed, worded as it was, until it has its own open ask or its issue is Done or Canceled. If none was filed this ISO week and there is at least one item, file it (with `seen_again: true` when an earlier generation exists). No sweep rows: file none. Never more than one a week.
- **Runbook.** One step per item, oldest first: `MCR-… (<state>, open since <date>): resume, close or reset it`, with an `open` action to the issue. Past 7 items, the 8th step points at the status update, which lists them all. `done_when`: `each item is acted on, or left on purpose until next week`.
- **After Zack closes it.** Closing the review means "I have seen these this week", not that the work is done: a row still stale goes into next week's.

**Stale asks.** In Step 1b item 3, an open ask whose cause is gone (the canvas merged, Zack made the decision, the blocker cleared) but that no rule above closes stays open: the run that finds it never closes it. It adds `{ "ask_id", "issue", "key", "why" }` to its ledger's `stale_asks`. The next run's Step 1b item 3 reads `stale_asks` from every ledger in `docs/factory/runs/` from the last 7 days (all lanes and file names), re-reads each why (the PR is still merged, the decision is still on the issue, the umbrella is still In Progress), and resolves the ask while it holds. When it no longer holds, the ask stays open with one ledger note and is not carried into this run's `stale_asks`. A ledger without a `stale_asks` key counts only through a `notes` line in exactly this shape: `Open ask <key> on MCR-… is stale: <why>.` No other wording marks an ask stale. Until it is closed, a stale ask is never listed in the Morning review or `checklist` and never upserted. A cause that comes back after the close files a new generation per the identity rules above. A resolve already replayed from `asks_pending` in Step 1b item 1 is not sent again.

**The ask file.** One JSON object per ask, written to a temp file and sent with `~/.local/bin/factory-asks upsert <file>`. Validate first with `~/.local/bin/factory-asks dry-run upsert <file>`, which prints the request and sends nothing. Exit 0 or 3 from a dry run means the ask is valid (3 only says there is no usable token); exit 1 lists what to fix.

```json
{
  "linear_issue_id": "<the issue's UUID from the Linear tool, not MCR-123>",
  "issue_identifier": "MCR-123",
  "project_id": "<id from .linear-project.json>",
  "project_name": "<name from .linear-project.json>",
  "kind": "follow_up",
  "ask_key": "apply-migration",
  "ask": "Apply the zone-minutes migration and merge its PR",
  "prompt_md": "<the prompt below, filled in>",
  "steps": [
    { "text": "Open the migration PR", "action": { "type": "open", "value": "https://github.com/<owner>/<repo>/pull/123" } },
    { "text": "Confirm the migration name with list_migrations" },
    { "text": "Merge the PR once the apply is confirmed" }
  ],
  "done_when": "list_migrations shows the migration applied and the PR is merged",
  "run_id": "2026-09-30-claude-2340"
}
```

`trigger_pr` and `where_to_look` belonged to checks; the helper refuses them on any ask. A human step or follow-up with a wizard adds `"wizard": "bash scripts/wizards/<file>.sh"`. A follow-up whose cause came back adds `"seen_again": true`.

**Runbook (KTD14).** Every ask is runnable without context: Zack opens it and knows what to do next.
- 1 to 8 numbered steps. Each is one plain instruction on one line, at most 200 characters, with at most one action: `open` (an `https://` URL only), `run` (one shell command of at most 300 characters, which Pulse shows with a Copy button and never runs), or `copy` (text of at most 500 characters).
- Steps name exact places: a screen path ("Today > This week > tap the Zone 2 card"), a URL, a file, a command. "Verify X works" is not a step.
- Write them from what the build actually touched (the screens, URLs, commands and TestFlight build in the diff and the PR), never guessed. Where the exact path is not known from the repo or the vendor's docs, the step says so and links the docs: no invented clicks (the wizard rule).
- A human step with a wizard makes running the wizard one of its steps: a `run` action whose value equals `wizard`.
- `done_when`: one line of at most 300 characters saying what good looks like, so Zack knows when to press Done.
- No secrets in any field. The helper refuses a malformed runbook, a bad key or a secret before anything is sent, and the RPC checks it all again.

**Prompt for a human step or follow-up** (`prompt_md`, 5 to 10 lines; it starts the work in a fresh session):

```
<What to do, in one sentence.> This is <MCR-123>: <issue title>.
<With a wizard: Run `cd ~/Developer/<repo> && bash scripts/wizards/<file>.sh` and follow its stages.>
<Context the next session needs, one or two lines: the PR, the park comment, the options for a decision.>
Done looks like: <done_when>.
Report back on <MCR-123>: what you did and anything that surprised you.
```

**Not an ask.** An item with nothing for Zack to do stays in the status update's prose:
- a report of what shipped;
- visual evidence the Morning check confirmed: the `Checked by agent:` line, never a follow-up (only its taste and cannot-check rows go into the one `other-morning-check` follow-up);
- a skipped live read: the factory redoes it, or files a follow-up for the part only Zack can do;
- a question hidden in a criterion: that becomes a `follow_up` with key `decide-scope` and the real question.

**When the helper cannot write.** Its exit code says what to do; the run never stops for asks.
- **Exit 1** (the helper refused the ask; nothing sent): fix the ask and send it once more. A second refusal is a one-line ledger note, and the item goes in the Morning review. A check refused as retired is never fixed into another kind: drop it with a ledger note.
- **Exit 2** (unreachable, timed out, rate-limited, server error): queue the call in `asks_pending`; the next run replays it.
- **Exit 3** (no usable token, or a missing tool) or a missing helper: queue the call in `asks_pending`, set `asks.warning`, and write `Asks not synced: <reason>` in the status update.
- **Exit 4** (the server refused the call for good: `invalid_*`, `secret_detected`, `project_mismatch`, `ask_not_found`): never queue or retry it. Note it in the ledger; a follow-up goes in the Morning review.

A resolve that finds the ask already closed (Zack pressed Done first) exits 0. Pulse shows every stored open ask whether or not tonight's marker landed, and says "asks not synced for this run" when it did not.

## Notes

- **Do not shadow built-ins.** This command wraps goal mode; it must never be renamed to `goal`, `loop`, or `schedule` (D-022). Claude Code, Codex, and Cursor all ship a built-in with at least one of those names.
- **Anything the harness refuses to run unattended is a human gate.** A prod migration apply, a dashboard toggle, a command that returns pending approval (Claude's auto-mode classifier, a Codex sandbox escalation, a Cursor run prompt). Park it, do not wait on it. If `/packets` missed the gate, say so in the morning report so the packet rule improves.
- **iOS repos.** One Mac runner builds one PR at a time, so land chunks in groups (`~/Developer/dev-workflow/rules/chunks.md` > Landing: group PRs): CI runs once per group, not per chunk. The clocks stop the run, same as web.
- **Spend cap.** Not enforced interactively. When the factory moves to a headless Routine launch, pass `--max-budget-usd` and add `budget` as a stop reason.

## Running on each harness

Steps 1 to 5 do not change. Only three things do: how the shift is started, how goal mode is armed, and who builds each chunk.

| | Claude Code | Codex | Cursor |
|---|---|---|---|
| Start | `/factory` | `$factory`, or "run the factory" | `/factory`, or "run the factory" |
| Goal mode (Step 4) | built-in `/goal <condition>` | Codex goal mode if this build offers it; otherwise stay in this turn and loop Step 4 yourself, never ending the turn between chunks | built-in `/goal <condition>` (its `CreateGoal` tool) |
| Build one chunk | Compound Engineering `/lfg` in a builder subagent | Compound Engineering `lfg` skill, in the main thread (Codex runs CE subagents sequentially) | Compound Engineering `lfg` skill, in a subagent when the model supports it |
| Model per `tier:*` | DISPATCH "Claude Code" column | DISPATCH "Codex" column (reasoning effort) | DISPATCH "Cursor cloud agent" column |
| Unattended setup | auto mode, plus `"Bash(gh pr merge:*)"` in `permissions.allow` of `~/.claude/settings.json` so Step 6 can merge after an apply | `approval_policy = "never"`, `sandbox_mode = "workspace-write"` with network on, for the repo | auto-run on for the repo, Linear MCP enabled |

- **Tool names.** Where a step names a Claude tool (`Agent`, `AskUserQuestion`, `Skill`), use the harness equivalent. On Codex the Compound Engineering tool map in `~/.codex/AGENTS.md` is the translation table. `AskUserQuestion` never applies here: the factory does not ask.
- **Linear.** Every harness needs its own Linear connection (MCP or connector). Step 1.0 checks it. Without it there is no queue, no ledger updates on issues, and no morning status update.
- **One harness per night per repo.** Two harnesses draining the same project race on `spec-ready` issues and on `main`. The ledger's `lane` says who ran; the fallback order is in DISPATCH.md.
