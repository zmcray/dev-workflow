<!-- Moved from the canonical AGENTS.md block (MCR-2720). Read on demand; binding when it applies. -->

# Build workflow (tool-agnostic)

This section defines how any coding agent works an issue in this repo, whether it runs on Claude Code, Codex, Cursor, or another harness. It describes *roles* first, then names the commands that fill them. If your tool has the named command, use it. If it does not, perform the role's described work natively. The workflow is the contract; the commands are conveniences.

## Two routing signals

Every issue carries up to two labels that decide how it gets built:

- `flow:*` says *how much rigor*: `flow:design`, `flow:standard`, or `flow:ship`.
- `prd-source` says *whether strategy thinking already happened* (the issue came from a Caspian PRD). If present, skip the Think phase: the strategy council already ran.

Classify by blast radius, not effort:

- `flow:design` ... new surface area, architecture, auth/data/payments, anything hard to reverse.
- `flow:standard` ... a meaty feature in known territory.
- `flow:ship` ... small, reversible, well-specced (copy change, config tweak, contained bug fix).

If an issue is unlabeled, triage it in ~30 seconds, apply the label in Linear, state the call in one line, and proceed.

## The four phases

| Phase | Role | Command implementation (use if available) | Native fallback (any tool) |
|---|---|---|---|
| **Think** | Founder/strategy lens: is this the right problem, framed the right way? | Compound Engineering `/ce-brainstorm` / `/ce-ideate` | Write a short design doc answering: problem, who it is for, the 10x version, what we are deliberately not doing. |
| **Plan** | Turn the issue (and PRD, if present) into a concrete, reviewed plan; consult the research corpus and record the research decision | CE `/ce-plan` (on `flow:design` its persona council gates the plan; on `flow:standard` skip the council and self-review, see Review depth) | Read `docs/research/INDEX.md`, write `docs/plans/[slug]-[date].md` (date at the end, never the beginning) with the metadata header below, include a Research decision (`reuse`, `extend`, or `none needed`), and self-review it against feasibility, scope, and security before writing code. |
| **Execute** | Implement through to a merged PR (CI green, then merge-on-green — see Discipline) | CE `/lfg` (plan gate > work > code review at the depth set in Review depth > apply fixes + commit > file residuals to Linear > browser test > commit/push/PR > CI watch, max 3 fix attempts), then the merge-on-green rule | Implement on a branch, write tests, run the review yourself or via `/ce-code-review`, commit, push, open the PR, watch CI to green, file any unfixed findings to Linear as issues, then merge per the merge-on-green rule. Delegate the CI watch, Actions log reduction, and per-file review passes to cheap/mid-tier subagents per Delegation; keep failure diagnosis and the merge call in the main thread. |
| **Learn** | Capture what worked and what the plan missed so the next build is easier | CE `/ce-compound` | Append a short "what worked / what the plan missed / new pattern" note to this repo's learnings (CLAUDE.md `## Compound Learnings` or a `LEARNINGS.md`). |

## Flow routing

| | has `prd-source` (Caspian-born) | no PRD (buildnote / ad hoc) |
|---|---|---|
| **flow:design** | Plan (+ architecture pass) > Execute > Learn | Think > Plan (+ architecture pass) > Execute > Learn |
| **flow:standard** | Plan > Execute > Learn | Plan > Execute > Learn |
| **flow:ship** | Execute (the plan gate is the only planning) | Execute |

On the night shift a `flow:ship` issue with `design:none` or `design:tweak` needs no `/ce-plan` or `/packets`: `/factory` Step 1c (spec check) writes its build packet from the issue as written and marks it `spec-ready`, or skips it with a one-line comment and `sort:needs-answers`. `flow:standard` and `flow:design` still get their packets from `/packets`.

## Review depth (pre-users rule, set 2026-09-04)

Review ceremony is sized to blast radius, not to habit. Until the product has retained users, the bottleneck is learning, not defects; CI already catches most of what the councils catch.

| Flow | Plan review | Code review | Wrap |
|---|---|---|---|
| `flow:design` | Full CE plan council + architecture pass | Full multi-persona council (`/ce-code-review`), all findings adjudicated | Full wrap: Linear sync, archive plan with Outcome, Learn |
| `flow:standard` | Self-review only (feasibility, scope, security, in the plan file); no persona council | **One pass**: the always-on personas only (correctness, testing, maintainability, project standards), delegated per Delegation; fix P0/P1 on-branch, file the rest to Linear without a second round | Linear sync + archive plan; Learn entry only if something non-obvious was found |
| `flow:ship` | None | One always-on pass, or none when the diff is under ~50 lines and CI is green | Linear sync only |

**Escalation stays mandatory.** Any diff on `flow:standard` or `flow:ship` that touches auth, sessions, tokens, RLS or grants, migrations, deletion or export, payments, or outbound fetch gets the full `flow:design` review regardless of label (see the escalation rule under Discipline below). Reviewers do not add persona passes on suspicion; they escalate the flow label and say why in Linear.

**No review-of-the-review.** One fix commit after the pass, then push. Do not re-run the council to validate fixes; CI and the merged-app check are the gate.

The **architecture pass** on `flow:design` only: a dedicated review of system design, data model, and failure modes on the approved plan (CE `/ce-doc-review`, or native). This is the one place a deeper architecture review still earns its cost; CE's plan council covers the rest.

## Effort (reasoning budget)

A separate axis from flow. Flow decides *which* phases run; effort decides *how hard the model reasons* while running them. They are orthogonal: a `flow:ship` fix can be reasoning-trivial, and a `flow:design` feature can be mostly boilerplate or a genuinely hard problem.

Effort is an ordered dial, lowest to highest:

`low` ... `medium` ... `high` ... `extra` ... `max` ... `ultracode`

Apply the chosen level with your tool's reasoning-effort control (on Claude Code, the `/effort` setting). These level names are owned by the tool and change over time, so use whatever your tool currently exposes and map by intent to the nearest step it offers. Do not hard-code a tool's effort syntax into a plan or an issue.

Pick the level by *reasoning difficulty*, not blast radius (blast radius is flow's job). Step up as these rise:

- *novelty* ... solved this shape of problem before, or net-new?
- *ambiguity* ... one obvious approach, or several plausible ones / multiple possible root causes?
- *subtlety* ... algorithmic, concurrency, security, or correctness traps?
- *simultaneity* ... how much must be held in mind at once to get it right (not files touched)?

`low` for mechanical, well-trodden work; `high` is the sensible default for real but familiar reasoning; `max`/`ultracode` for novel, subtle, or high-stakes problems where deeper reasoning earns its cost.

Set effort at pull-down, against the actual task, and re-tune per phase. Unlike flow, effort is not fixed for an issue... planning a hard design may warrant `max` while its implementation runs at `medium`. Set it at the start of the Plan phase and again at the start of Execute.

Out of scope here: parallel orchestration and run-persistence are separate axes, not governed by this dial (see `goal-runs.md`).


## Discipline that holds on every flow


- **Branch from a fresh base:** before creating the feature branch, check out the default branch and pull it from origin — never branch from a stale local HEAD or a leftover feature branch (that is where PR merge conflicts come from). Then use the Linear `gitBranchName` if the issue has one, else `feat/[short-slug]`. Never work on `main`.

- **Merge on green (auto-merge):** when CI is green, merge the PR (squash for a single-chunk PR, rebase for a group PR, one merge commit for a `/factory` apply line; see Landing), pull the default branch, and post a "PR merged" comment to each chunk's Linear issue. This holds in every session, interactive ones included: the rule is Zack's standing go-ahead to commit the work he asked for, open the PR and merge it, so never end a turn asking whether to merge and never hand him the merge button (D-042). This go-ahead covers Zack's own repos that carry this workflow block; in any other repo, ask before pushing or merging (D-043). When CI is still running at the end of the work, wait for it in the same turn (one blocking watch, never a loop of status calls) and merge; if the harness cannot wait, say in one line what the PR waits on and merge it at the start of his next message, unasked. The only PRs left open for him are the ones a rule parks: red or blocked CI, a repo's own review fence, `"automerge": false`, a `before merge` human step, a migration waiting for its apply. This is the one copy of that list; other files point here. Never merge a red or blocked PR. Multi-issue runs are strictly sequential: merge landing group (or lone chunk) N before branching N+1 (one exception: on `/factory`, a chunk may branch from a green migration chunk that is waiting for its prod apply, per `/factory` > Migrations go last); if a PR cannot merge, stop the run there and do not skip ahead (a PR still red after its retry is a `failed` chunk instead; see `goal-runs.md`). Opt out per-repo with `"automerge": false` in `.linear-project.json`. (PR review is not a gate in this workflow; quality gates are CI plus reviewing the live app after merge.)
- **Agent check after merge (every session outside `/factory`):** after merging a PR that changes a web screen, look at it the way the factory's Morning check does, before session close. The night checks only its own merges, so without this a screen built in a day session or a `/goal` run gets no look at all (telos, 2026-11: 10 of 14 screen PRs). Approved by Zack on 2026-12-01 (D-041).
  - **Which PRs.** A PR changes a web screen when it touches a file the repo's `scripts/vercel-ignore.sh` counts as a screen (its `SCREEN_PATHS`, minus `NOT_SCREEN_PATHS`), or, in a repo without that script, a page, route, component, style or public asset. A change to build config alone (`package.json`, a lockfile, `tsconfig*.json`, `*.config.*`) is not one.
  - **What to check.** Each acceptance criterion about how a screen looks or behaves that no merged test asserts. With no written criteria, the screens the PR touched, against the issue text and its canvas.
  - **How.** `/factory` > Morning check > Per row, steps 1 to 6 (browser, where to look, which screen, sign-in, capture, compare), on the default branch after the merge. Previews are usually behind Vercel sign-in, so the repo's `factory.check` (`check.url`, or `check.start` on seed data) is usually the way in. At most 6 screenshots per criterion and 15 minutes per PR.
  - **Record.** Step 7's Linear comment with the screenshots: `Agent check (<YYYY-MM-DD> session): looks right | looks wrong: <one line> | cannot check: <reason>. Criterion: <text>. Page: <url>.` No ledger row: only the night keeps a ledger.
  - **Act.** A plain defect (cut off, hidden, overlapping or overflowing, a number in the wrong format, a console error from that page) gets a Bug, filed as the Morning check files it. Before a row stays cannot-check, take the Morning check's second look (the PR's own screenshots; a screen not live yet goes on the record, not to Zack). A taste call or a cannot-check left goes to Zack in plain words (what changed for him, where he sees it, what to decide; no issue IDs) in the session's closing message, or on the status update's `Not eyeballed:` line in a hands-off run. Never an ask: he is in the session, or he reads the status update.
  - **No way in.** A repo with no `factory.check` and every URL behind sign-in is `cannot check: needs sign-in`. Say so, and name the fix: a `factory.check` block (`setup.md`).
- **Test-first (design + standard):** write the failing test before the implementation for each unit of work.
- **Commits:** conventional commits with the issue ID appended, e.g. `feat: implement upload flow [MCR-123]`, so Linear auto-links. One commit per chunk, even inside a group PR. Commit on the branch and leave the working tree clean before picking up the next chunk. **Planning and docs PRs name no issue ID:** Linear links a PR to every issue its branch, title, commit subjects or body names, and moves each one to In Progress when the PR opens. A plan, brief, ledger, wizard or other docs PR names no issue ID anywhere (branch `docs/circuit-player-plan`, never `docs/mcr-123-...`; nor title, commit subjects or body). After opening it, comment the PR URL on each related Linear issue. **Docs ride together (D-053):** every PR is a CI run, so a doc never gets a PR of its own when it can ride. A doc tied to a code chunk (its plan update, its checkpoint, a plan archived when its last chunk lands) rides in that chunk's PR. Every other doc a session writes (plans, briefs, checkpoints, records such as a deploy log) goes into one docs PR at session close, or in `/factory` the night's one docs PR (Step 5). **Never write a contributing word before an issue ID** (`Part of`, `ref`, `related to`, `towards`, `updates`, `contributes to`) in any PR: Linear starts the issue on open and then never closes it on merge, even when the branch and title also carry the ID.
- **Scope is the PRD (kick-back rule):** if the issue carries `prd-source` and the work wants scope beyond what the PRD defines, do not expand scope here. Post a Linear comment ("Scope exceeds PRD: [reason]. Kicking back for Caspian EXPAND."), move the issue to Backlog, and stop. Strategy changes go through Caspian, not the build loop.
- **Escalate up only (escalation rule):** if work reveals a bigger blast radius than the label implies (auth, data migration, new architecture), escalate to the higher flow, update the label, and post a one-line Linear comment explaining why. Never de-escalate mid-build.
- **Residuals go to Linear:** any review finding you do not fix becomes a Linear issue on the Mcraygroup team, severity mapped to priority. File it under the issue creation contract (`linear.md`): project, the `<Epic>: hardening` milestone, priority, and a `flow:*` label. Do not weaken, skip, or mock a failing assertion to get CI green.
- **Migrations reach prod separately from code:** deploying code does NOT apply database migrations. The auto-migration-to-prod path (`setup.md`) must already exist; when an issue adds a migration, confirm it actually reaches the prod DB — the code deploy won't carry it. Additive migrations (new columns/tables) deploy safely alongside the code; for a destructive/renaming one, apply the migration first, confirm, then ship the code. **What counts as a migration:** a schema or data change to a deployed, shared database that the code deploy does not carry (a Supabase `supabase/migrations/` file, anything applied to a prod or staging DB). A local or disposable database is not one: a SQLite cache rebuilt from committed files, a dev or test database, an upgrade the app runs on its own database when it starts. That is ordinary code, with no apply step, no prod path to confirm and no park; it builds and merges like any other chunk. It still gets the `flow:design` review when it rewrites data people saved.
- **Standing approval: who may apply a prod migration without asking.** Two kinds; either one covers the apply, and nothing else does. Without one, applying is a `gate:human` approval: Zack's yes, asked in the session or as a Pulse ask, never a wizard. On his yes the agent applies, checks and merges (`chunks.md` > Wizards for human procedures).
  - **Plan approval.** Zack's approval recorded on a plan umbrella (as on MCR-2446 and MCR-2563), with its terms. It covers exactly the migration chunks it names. Anything destructive or not on its list needs his explicit word.
  - **Class approval: additive migrations only (Zack, 2026-11-06).** Only in a repo whose `.linear-project.json` sets `"factory": { "migration_approval": "class" }`. `"class"` means **additive-only**: the migration adds things and narrows access, and never changes, removes or widens anything that exists. It covers a migration when **every top-level statement** is additive.
    - **Classify the SQL, never the label.** Run `node ~/Developer/dev-workflow/scripts/migration-class.mjs <file.sql>...` on the exact file bytes in the PR. Exit 0 (`additive`) is covered. Exit 1 (`gated`) prints each statement that is not, and the migration needs Zack. The chunk's own label, title, packet or a comment in the file saying "additive" counts for nothing. The script strips comments, hides string literals and dollar-quoted bodies, splits on `;`, and matches each statement against the lists below. DML inside a function body is code, not a data change. Anything it cannot parse, or does not recognize, is gated: **unsure means gated**.
    - **Additive (applies without Zack):** `create table` with row level security enabled in the same file; `alter table ... add column` that is nullable or has a default (`not null` only with a default); `create [unique] index`; `create [or replace] view` that is `security_invoker`, or revoked from `anon` and `authenticated` in the same file; `create [or replace] function` (a `security definer` one needs `set search_path = ''` and its execute revoked from `public`, `anon` and `authenticated` in the same file); RLS changes that only narrow access: `enable` or `force row level security`, and `create policy ... as restrictive`; housekeeping: `comment on`, `alter function|view ... owner to postgres`, `alter function ... set search_path`, `create schema|sequence|type|domain`, `alter type ... add value`, `revoke` on an object the same file creates, grants to `service_role` only, `insert` into a table the same file creates, a trigger on a table the same file creates, `begin`/`commit`, `set local lock_timeout`, `lock table`, `notify pgrst`, and a `do` block that is a read-only guard (reads the catalog and raises; no DDL, DML, `execute` or `perform`).
    - **Gated (Zack applies):** any `drop` or `rename`; `alter column ... type`; `set not null` on an existing column; a top-level `insert` into an existing table, `update`, `delete`, `truncate` or `merge` (a backfill or data fix); any grant to anyone but `service_role`, including the app's own roles (`chief_of_staff`, `prompt_writer`, `argus_agent`), since every grant widens access; a permissive `create policy`, any `alter policy` or `drop policy`, `disable row level security`; a constraint or trigger added to an existing table; `create role|extension`; anything in the `auth`, `storage`, `vault`, `cron`, `realtime` or `supabase_*` schemas, or a view that reads them; a `do` block that changes anything or runs dynamic SQL; any statement not on the additive list.
    - Evidence still required: the PR is green and carries the migration's own database tests; the apply is byte-identical, with pre- and post-apply checks and the md5 match posted on the PR (`/factory` > Step 6). A class-approved migration still gets its own PR, and Step 6 re-runs the classifier on the PR's bytes right before the apply. In a `/factory` run it applies only in the end-of-night batch, never mid-shift.
    - **By day too (Zack, 2026-12-03, D-049).** A day session may apply a class-approved migration without asking. It runs `/factory` > Step 6 on the line, every item as written, with its other pushes done first, so the proof is the night's: the classifier re-run on the PR's bytes, a green PR that is up to date, a byte-identical apply, the checks before and after, and the md5 match posted. This covers a class approval only. A plan approval keeps its own terms, and a migration with no standing approval still needs his yes in the session.



## Plan file convention (design + standard)

Plans live in `docs/plans/[short-description]-YYYY-MM-DD.md` (date at the end, never the beginning; if that name is taken, add a counter before the date, `[short-description]-2-YYYY-MM-DD.md`; archive completed plans to `docs/plans/archive/`) with this header so the execute phase and any wrap step can find them:

```
---
Created: [timestamp]
Flow: [design|standard|ship]
Linear Project: [name or "none"]
Linear Issue: [ID or "none"]
Linear Branch: [gitBranchName or "none"]
Task: [one-line description]
---
```

Every design or standard plan also includes:

```markdown
## Research decision

- Decision: [reuse | extend | none needed]
- Evidence: [linked topic claim IDs, or why no corpus evidence is required]
- Additional research: [specific gap and method, or none]
```

`extend` is reserved for a gap that could materially change the plan. Add resulting evidence to `docs/research/` before the issue closes.

## Session close

When the build session ends: move the Linear issue to **In Review** (or **Done** if shipped, or leave **In Progress** if paused), post a session-summary comment (what shipped, PR + CI status, commit count, tests, agent check results, residuals filed, loose ends), archive the plan with an `## Outcome` note, and run the Learn phase for design/standard flows. Then post the project status update and print the hygiene check counts (`linear.md`). By session close the PR should already be merged via the merge-on-green rule (Discipline above); if auto-merge was skipped or blocked, flag the unmerged PR as a loose end rather than merging during close.

## Claude Code accelerators

On Claude Code the workflow runs on Compound Engineering plus two conveniences: `/ce-plan` (Plan), `/lfg` (Execute, one issue through a green PR), `/ce-code-review`, `/ce-compound` (Learn), `/packets` (plan → labeled Linear chunks), the built-in `/goal` (hands-off run across issues), and `/factory` (the night shift: `/goal` over everything `spec-ready` in the repo until 6:00 AM or 12 hours, whichever comes first, with a run ledger in `docs/factory/runs/`). `/lfg` itself never touches Linear and never merges... the rules in AGENTS.md and `~/Developer/dev-workflow/rules/` do that: after `/lfg` reports a green PR, apply merge-on-green, post the Linear comment, and run session close. These commands are conveniences layered on these rules, not a separate process. Any other harness reads this file and runs the same workflow directly.
