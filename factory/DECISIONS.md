# Decision Log

Every load-bearing choice in the factory, with rationale and basis. Format: **Decision / Why / Based on**. Newest decisions append at the bottom. A reversed decision gets a strikethrough and a pointer to its replacement, never a silent delete.

All "Based on" citations trace to `docs/research/2026-08-state-of-practice.md` unless noted. Research date: August 2026. Re-validate anything infrastructure-priced or vendor-shaped before acting on it after ~Q1 2027.

---

## D-001: Two-shift operating model (day = judgment, night = throughput)

**Why:** Human review capacity, not agent throughput, is the industry-wide ceiling. Concentrating human attention at phase boundaries (spec, mockup, decomposition, morning triage) and letting agents run unattended between them is the pattern successful teams converged on. Continuous mid-implementation supervision is the documented anti-pattern.
**Based on:** Convergent findings across all research passes; O'Reilly agentic code review; Codacy PR-bottleneck analysis; Simon Willison's parallel-agent workflow writing.

## D-002: The build packet gates the night queue

**Why:** Carefully specified tasks need dramatically less review than open-ended ones (~28% of small well-defined agent PRs merge almost instantly; big ambiguous ones stall). The packet (spec + EARS acceptance criteria + artboard + file scope + out-of-scope) makes every night issue self-verifiable and scope-fenced.
**Based on:** Spec-driven-development convergence (GitHub Spec Kit, Amazon Kiro, OpenSpec all use Specify→Plan→Tasks→Implement with human gates); Augment pre-merge verification guide.

## D-003: Mockups on agent-legible substrates, approved before code

**Why:** An approved mockup in real HTML/CSS or real components (Claude Design, Figma Make code layer, v0) is implementation input, not a picture of one. Agents that screenshot their own output and diff against the approved artboard converge far faster than agents working from prose. Every hour of design approval removes review hours downstream.
**Based on:** Design-tooling research pass; Figma MCP + Code Connect pattern; the Figma/Claude/Playwright triad write-ups.

## D-004: Linear is the dispatch layer; the board is the audit trail

**Why:** The industry converged on the issue tracker as the agent dispatch surface (assign an issue to an agent like a teammate). We already run this way; the factory extends it with `night-eligible`, `lane:*`, and `class:*` labels. Every agent judgment call gets logged as an issue comment so a reviewer can follow a build without a terminal.
**Based on:** Linear for Agents; Copilot cloud-agent Linear GA (Jul 2026); existing McRay Group AGENTS.md conventions.

## D-005: One agent, one issue, one isolated environment, tiny diff

**Why:** Universal baseline for parallel agent work. Small single-purpose diffs merge fast and review fast; file-scope partitioning at decomposition time is the #1 prevention for overnight merge-conflict pileups.
**Based on:** Worktree-per-agent consensus; merge-queue bottleneck analysis (tianpan.co); the 59-PRs-in-one-night postmortem.

## D-006: Cloud VMs are the default night substrate; local worktrees are the fallback (and the iOS answer)

**Why:** The unit of parallelism shifted in 2026 from local git worktrees to forked cloud microVM snapshots (Morph Infinibranch <250ms forks; Cursor Builds default; Blaxel 25ms resume). Fork one warm environment N times instead of booting N. Strongest proof: 40%+ of Cursor's own monorepo PRs come from cloud agents. Exception: the sandbox wave is Linux-first, so the iOS lane stays on local macOS (or Mac CI).
**Based on:** Cloud/VM zeitgeist research pass (late Aug 2026); Cursor cloud-agent lessons post.

## D-007: Event-driven dispatch, not hand-launched batches

**Why:** The mid-2026 vendor convergence: agents subscribe to the queue (issue reaches night-eligible = dispatch event; that label is retired by D-029, and `spec-ready` with no `gate:human` or `ops` is the event now) via Routines, webhooks, or a GitHub Actions cron. Removes the human as nightly launch operator.
**Based on:** Cursor event-driven cloud agents (Aug 19, 2026); Codex event integrations; Claude Code Routines/Dispatch.

## D-008: Verification ladder with an independent, cross-model reviewer

**Why:** The gate must be independent of the producing agent. Cross-model independence (Codex reviews Claude's work and vice versa) is strictly stronger than cross-session independence: different models have different blind spots. Ladder: build/tests → self-check vs acceptance criteria + artboard (screenshot loop) → adversarial cross-model review → CI re-runs everything as the hard gate.
**Based on:** Augment dual-verifier CI pattern; Tenki review-gate; the three-harness setup (D-014).

## D-009: Auto-merge is earned per task class, starting with class:safe

**Superseded by D-027 (2026-10-09).**

**Why:** Trust is graduated, not granted. Draft-PR + morning review first; copy/config/contained fixes graduate to merge-on-green after a clean supervised week; features stay morning-reviewed until random spot-checks stop finding anything. A calibration miss demotes the class.
**Based on:** Auto-merge-as-earned-privilege consensus; Autonoma quality-gate writing; AI-co-authored PRs carry ~1.7x latent issues (merge-queue research).

## D-010: Flake quarantine + 3-attempt CI cap + strictly sequential merges

**Why:** The two documented overnight killers are flaky tests (agents burn all night pushing speculative fixes at flakes) and merge-queue pileups (agents aggressively re-queue = self-DoS). Pre-flight mergeability checks and rebase-before-PR are mandatory.
**Based on:** paddo.dev auto-fix lifecycle; tianpan.co merge-queue analysis; overnight-run postmortems.

## D-011: iOS line — generated projects, pbxproj write-block, XcodeBuildMCP, snapshot ladder

**Why:** Agents cannot reliably edit `.pbxproj` (UUID-cross-referenced format; small edits corrupt it) and parallel branches conflict on it constantly. Fix: Tuist/XcodeGen manifests as source of truth (`.xcodeproj` gitignored), SPM-first structure, and a PreToolUse hook blocking pbxproj writes outright. XcodeBuildMCP (Sentry-maintained, JSON errors by file:line) makes the headless build-test-simulator loop work. Verification: XCUITest for flows, swift-snapshot-testing in CI, simulator screenshot loops vs artboards. Signing stays human-owned; agents only trigger the fastlane lane.
**Based on:** iOS pipeline research pass; blakecrosley.com practitioner's guide; Tuist conflict analysis.

## D-012: iOS CI ladder — Xcode Cloud free tier → Cirrus/Depot → Mac mini

**Why:** GitHub-hosted macOS runners are ~10x Linux pricing; fine for a required smoke check, wrong for the heavy suite. Xcode Cloud's 25 free hrs/mo covers the start; Cirrus ($150/mo flat, unlimited) or Depot when outgrown; a self-hosted Mac mini ($700–1,200 amortizing to $20–35/mo) is the best cost lever at real volume.
**Based on:** iOS CI cost research (cicdcalculator, Bitrise 2026 runner roundup, self-hosted-minis writeups).

## D-013: Best-of-N reserved for class:hard, capped at 3, cross-harness

**Why:** Parallel attempts with a verifier are validated (1−(1−p)ⁿ lift) but verifier-bound: the 100-attempt tournaments are demos, not practice. One attempt each from Claude, Codex, and Cursor buys more diversity than N same-model attempts. The verifier ranks diffs against the packet's executable acceptance criteria; only the winner opens a PR.
**Based on:** Best-of-N / LLM-as-verifier research; cross-model diversity reasoning (D-008).

## D-014: Three harnesses with fixed lanes; AGENTS.md is the single contract

**Why:** Zack deliberately runs Claude Code, Codex, and Cursor to spread tokens and learning. Lanes match current strengths: Claude Code = judgment + iOS; Cursor = web cloud fleet (most industrialized cloud-agent infra); Codex = independent review + overflow. AGENTS.md keeps workflow rules in one place so the Learn phase compounds once, not three ways. Token-plan headroom is a legitimate dispatch-time routing input; it never enters the packet.
**Based on:** User decision (2026-08); harness-capability research; the cross-model review argument (D-008).

## D-015: Build on platform primitives, not orchestration wrappers

**Why:** The pure orchestration-startup layer is consolidating (Terragon shut down; Conductor survives as a local tool) while platform vendors absorbed the fleet layer (Claude cloud sessions/Routines/Managed Agents, Codex cloud tasks, Cursor cloud agents) and sandbox infra commoditized. Monthly audit: delete any homegrown orchestration a vendor primitive now covers.
**Based on:** Fleet-orchestration research pass; market-consolidation signals.

## D-016: Instruction quality is the compounding asset

**Why:** The strongest finding from teams running production agent fleets: effectiveness scales with the quality of the repo's agent documentation, not project size or model choice. Every failure traces upstream to a packet-template or AGENTS.md fix, not just a code fix. The factory's real asset is the accumulated instruction set.
**Based on:** iOS practitioner's guide (8 production apps); the Learn-phase convention already in McRay Group AGENTS.md.

## D-017: This repo replaces dev-workflow

**Superseded by D-026 (2026-10-09):** it went the other way.

**Why:** The factory needs a versioned, harness-readable home for strategy, decisions, and templates ("specs live in the repo" applies to the factory itself). `software-factory` is that home; `dev-workflow` will be deprecated once templates and docs migrate and every wired repo points here.
**Based on:** User decision (2026-09-02).

## D-018: Home-grown OS objectives + roadmap remain the strategy layer above Linear

**Why:** Linear tracks execution (issues, phases); the Supabase OS (`os.objectives`, `os.roadmap_items`) tracks objectives and weekly commitment. The factory registered as objective `os-two-shift-factory` under the `os` workstream so strategy sessions and weekly reviews surface it.
**Based on:** Existing McRay Group OS conventions (roadmap contract v1, 2026-07-21).

## D-019: Fork a small set of mattpocock/skills; do not subscribe to the plugin

**Why:** Four of Matt Pocock's skills fill the factory's thinnest spot, the day-shift front end: `grilling` (frontier-of-questions interview, recommended answer per question) gates the packet; `domain-modeling` keeps a `CONCEPTS.md` glossary and ADRs so every agent speaks the same terms (the direct lever on D-016); `code-review` splits Standards from Spec in parallel subagents and enforces the file-scope fence at review time; `wizard` scripts the steps only a human can do (secrets, dashboards, signing). Forked rather than installed as the read-only plugin because each is rewritten on day one to Linear, the build packet, and our labels, and because the Learn phase must be able to amend them. The other 33 skills duplicate Caspian, zmcray-plan, lfg, and CE. Upstream hash recorded in `skills/UPSTREAM.md`; back-port check folded into the monthly D-015 audit.
**Based on:** Review of https://www.aihero.dev/skills and the mattpocock/skills repo (2026-09-09); user decision (2026-09-09).

**Amended 2026-09-21:** the glossary file is `CONCEPTS.md`, not `CONTEXT.md` as first written. compound-engineering already maintains `CONCEPTS.md` in the Learn phase (live in telos, argus, motus, saidso); a second file would have split the vocabulary between a read path and a write path. The forked `domain-modeling` skill now writes to `CONCEPTS.md` in CE's format. Lesson for the Learn loop: before introducing a repo-level convention, grep the wired repos for an existing one.

## D-020: A daily hour replaces the Thursday factory day; tank first

**Why:** Bet → shape → design → commit → spec does not fit in one day alongside everything else. The line is unchanged; it is spread across the week as one calendar hour per day plus a 20–30 minute morning verify. Two hours a week are mapping days (ideas, shaping, design, council); the rest are spec days. Every hour opens with a tank check, and a low `spec-ready` queue turns any day into a spec day, because an empty tank wastes a whole night while a late idea costs nothing. Nights are expected to end early on queue-empty or budget stop; both are normal.
**Based on:** User decision (2026-09-21). Supersedes the "Factory day (Thursday)" rhythm in the original manual.

## D-021: Small parallel-safe chunks, with complexity on the chunk and the model chosen at dispatch

**Why:** Small single-purpose diffs are the proven unit (D-005): they review in minutes, fail cheaply, and let several agents work at once. Chunks declare file scope; disjoint scope with no dependency forms a wave that may build concurrently, while merges stay strictly sequential (D-010). Each chunk carries one `tier:*` label (mechanical / moderate / judgment) describing how hard it is to get right. Model names never enter an issue or packet, consistent with D-014 (routing stays out of the packet) and the canonical rule against hard-coding tier names; `DISPATCH.md` is the single tier-to-model map. A plan that is mostly mechanical and moderate also stretches a limited credit budget furthest. `/zmcray-plan` enforces the size bar, file scope, waves, and tier label as of 2026-09-21; tier-aware dispatch and parallel waves land with Phase 2.
**Based on:** User decision (2026-09-21); D-005, D-010, D-014; AGENTS.md Delegation and Effort sections.

## D-022: Compound Engineering is the engine; the house layer stays thin

**Why:** A 30-day usage audit (2026-09-21) showed `/ce-work` 65 runs, `/ce-code-review` 64, `/ce-plan` 61, `/lfg` 39, against `zmcray-plan` 1 and `zmcray-execute`, `-status`, `-checkpoint`, `-retro` at 0-2. CE won planning and building; the house layer survives only where CE has nothing: the council (`/caspian`), the night loop (`/goal`, `/zmcray-build`, `/zmcray-wrap`), and repo wiring (`/zmcray-kickoff`). CE skills are never forked or patched (plugin updates would overwrite them); house rules reach CE through the canonical AGENTS.md block, which every session loads. One new command, `/packets`, bridges a finished `/ce-plan` to Linear chunks, which is the piece CE lacks: CE parallelizes units inside one session and one PR, while the factory needs separate chunks that different agents can pick up. Five unused commands archived, not deleted. The chunk rules first written into `zmcray-plan` earlier the same day were in the wrong place and moved here.
**Based on:** Session-transcript usage counts, 2026-08-22 to 2026-09-21; user decision (2026-09-21). Open follow-up: one `STRATEGY.md` per full-line product (`/ce-strategy`), starting with telos, as the yardstick for the Bet stage.

**D-022 amended 2026-09-21 (same day):** the first cut kept `/goal`, `/zmcray-build`, and `/zmcray-wrap` because their run counts were high. That misread the evidence. `~/.claude/commands/goal.md` was a personal command with the same name as Claude Code's built-in `/goal`; personal commands take precedence, so every typed `/goal` silently ran the zmcray build loop, which is where the high counts came from. The owner's intent was the built-in. All three are now archived; the built-in `/goal` plus `/lfg` is the night loop, and the behaviors `/lfg` lacks (Linear pickup and sync, merge on green, session close, chunk sweep, pull order, budget stop) live in AGENTS.md > Autonomous runs. House layer: `/caspian`, `/packets`, and `/zmcray-kickoff` (kept only because `/caspian` calls it). Lesson: a usage count says a command ran, not that the user chose it.

## D-023: Caspian v3 ... lenses and a cross-model Red Team, not personas; an output contract the factory can consume

**Why:** Three research passes (2026-09-21: a cold design audit, a 30-session usage study, and a benchmark against CE, gstack, mattpocock, Ryan Singer's shaping skills, SVPG, and the multi-agent-debate literature) agreed on the diagnosis. Caspian's thinking held up; its output did not: 40% of issues it wrote were ever built, 0 of 6 PRDs carried the mandated Later Shelf / appetite / skeleton, and every issue left without acceptance criteria, so nothing was `spec-ready`. Six lock gates were answered "lock" without adjudication; a stored learning was recorded and then ignored three weeks later; the Linear back-write failed silently on the happy path. On mechanism, the literature is clear: identity-label personas on one model do not improve reasoning (Zheng et al. 2024) and can degrade it (Gupta et al. 2024); what works is heterogeneous models with structurally opposed stances (Heter-MAD 2025; Liang et al. 2024) and batched question rounds with a recommended answer (grilling; gstack decision briefs). v3 keeps the five reasoning lenses and the cross-model Red Team (the two parts that were already right), cuts six gates to two, treats learnings as overrides, argues sequence not scope, adds PACKET mode and a four-risk exit gate, verifies the Linear write, and loads ~2.5k words at start instead of 28k. Output now carries loop sentence, appetite, skeleton M1 with executable acceptance criteria and `tier:*`, sequence line, Later Shelf with kill dates, and a decision log, which is exactly what `/ce-plan` → `/packets` → `/goal` consume.
**Based on:** scratchpad reports `research-caspian-audit.md`, `research-caspian-usage.md`, `research-caspian-synthesis.md`; user decision (2026-09-21, "rebuild").

## D-024: `/factory` is the night line; a budget stops it, a ledger reports it

**Why:** Typing `/goal <objective>` per night made the human choose the work; the queue already knows. `/factory` takes no argument, drains everything `spec-ready` and ungated in the repo, and stops on the first of: queue empty, chunk cap, stop time (no new chunk after stop minus 45 min, never kill mid-PR), or a hard stop. Prior art converged on per-item budgets plus a ceiling, "don't start what you can't finish", two stop paths (graceful finishes and merges; hard parks the branch unmerged), and an incrementally written ledger so a crash still leaves a morning. Claude Code natively gives the keep-going loop, dollar and turn caps, and typed stop reasons; wall clock, chunk cap, and ledger are the skill's. Recommendations taken: interactive v1 in a terminal (headless Routine launch waits on the unattended-approval problem), ledger as `docs/factory/runs/<date>.json` in-repo (an `os.factory_runs` table when the migrations pipeline owner is found), budget config as a `factory` key in the existing `.linear-project.json` with defaults in DISPATCH.md. Not named `goal` (D-022).
**Based on:** `docs/research/2026-09-23-factory-run-shape.md`; user decision (2026-09-23, "I'll take your recos").

## D-025: Chunks land in group PRs; CI is tiered by default

**Why:** D-021's small chunks are the right unit of work and review, but at one PR per chunk they made CI the bottleneck. On Motus a 12-chunk feature cost about 8 runner-hours on one iMac, and each PR spent about 10 of its 19 minutes on UI tests unrelated to the change. The fix separates the review unit from the CI unit:
- A **landing group** of about 4 consecutive chunks on one epic chain shares a branch and a PR, with one commit per chunk.
- Group PRs rebase-merge, so one revert still undoes one chunk.
- Escalation-list and `gate:human` chunks still land alone.
- Every repo's CI is tiered: a path-mapped PR gate under about 10 minutes, one build reused by every test step, and full suites, archives and deploy jobs on the default branch as the backstop.
- Flaky tests are quarantined, not deleted, and a runner is added before coverage is cut.

This extends D-010: merges stay strictly sequential, now per group.
**Based on:** `docs/research/2026-09-26-ci-speed-vs-fidelity.md`; user decision (2026-09-26, "do the reco… all repos, now and in the future"). Canonical text: zmcray/dev-workflow#9.

## D-026: dev-workflow is the one source; software-factory is archived

**Why:** Two repos held the factory's rules and they disagreed on five points (the 2026-10-09 setup review). dev-workflow is what deploys: the core block, `rules/`, the commands, the skill sync and the launch agents all run from it, and every wired repo's AGENTS.md points at its paths. Moving the other way would have touched every app repo, both Macs and 26 Codex skill files, and would have put private rules in a public repo. software-factory's docs, templates and skills moved into `factory/` with their history (git subtree); its research and plans joined `docs/`. The repo is archived with a pointer README. Renaming dev-workflow to "factory", with a symlink at the old path, is a separate follow-up.
**Based on:** User decision (2026-10-09, "recos"); `docs/plans/factory-hardening-2026-10-09.md` Unit 3.

## D-027: Every class merges on green

**Why:** The core block has merged every PR on green since September (229 factory chunks), while D-009 still said auto-merge was earned per class. Drafting `flow:design` chunks was weighed and rejected: a draft does not stop the run, but every chunk chained behind it waits for the morning, and design chunks usually sit at the head of chains of 6 to 11 issues. The safety comes from CI instead: PR CI runs the real suites, and a red main is reverted rather than built on. Three things still wait for a person: a parked chunk (draft PR + `gate:human`), a migration chunk awaiting apply (green PR, not merged), and a failed chunk. A repo can still opt out with `"automerge": false` in `.linear-project.json`.
**Based on:** User decision (2026-10-09, "recos"); the 2026-10-09 pulse ledger (chains waiting behind one chunk).

## D-028: A stuck chunk fails and the run moves on

**Why:** The old block said stop the run; `/factory` said mark it failed. A chunk still red after its retry (one tier up) is marked `failed` with a Linear comment, its PR is closed or left as a draft, and the run skips chunks that depend on it or share its files. It never merged, so it cannot hurt anything else. Hard stops are kept for what can: an unmergeable PR, a red baseline at run start, and a red main that one revert does not fix (`rules/goal-runs.md`; `commands/factory.md` > Red main).
**Based on:** Settled in the rules text by the proof-before-merge and slim-core work (2026-10-09); recorded here.

## D-029: `night-eligible` is retired

**Why:** /packets told a human to apply it, but the factory never checked it, so it gated nothing. The night queue is `spec-ready` with no `gate:human` and no `ops`. A person enters the loop through `gate:human`, which the factory does honour. The label is removed from the docs and from Linear.
**Based on:** User decision (2026-10-09).

## D-030: Plan filenames put the date last

**Why:** The global rule is `docs/plans/<short-description>-YYYY-MM-DD.md`, but the Compound Engineering `ce-plan` skill wrote the date first. The fix is at the source: the house fork of `ce-plan` now writes date-last names, so the core block needs no override note. Plans already written with the date first keep their names.
**Based on:** User decision (2026-10-09).

## D-031: Fewer asks: class approval for migrations, one ask per batch, a weekly review

**Why:** From Oct 14 to Oct 17 the factory filed 52 asks and left 38 open in Pulse. About 16 of them needed no fresh decision from Zack. Six Pulse repair migrations each got their own authorization ask and wizard, although every one only replaced a function granted to `service_role`. Stale-started issues came back nightly as a follow-up he answered by marking them Done. One incident filed two follow-ups on the same Bug. An ask that depended on another ask ran the same wizard twice. Sampling and repo lookups an agent could do were filed as human steps, and telos judgment calls were refreshed every night for two weeks. Six changes: (1) a type-based standing approval for prod migrations, opt-in per repo, with a re-check on the exact bytes before the apply (`rules/build.md` > Standing approval); migrations it does not cover share one batch ask. (2) The sweep closes merged-but-open issues itself; stale rows stop filing a nightly follow-up. (3) One follow-up per Bug per night, and no `restore-baseline` while the deciding re-run is still going. (4) An issue waiting on another ask gets no ask of its own. (5) Agent-doable work is done first, so the ask carries a recommended answer; spec gaps go on a `Needs spec first:` line. (6) ~~Asks older than 7 days, and issues stale for a week, go into one weekly review per project.~~ (Replaced by D-037: only issues stale for a week go into the weekly review; an ask keeps its own row. The weekly review itself is retired by D-056.)
**Based on:** The 2026-10-17 review of `os.factory_asks` (Oct 14 to Oct 17); user decision (2026-10-17, "draft all six"), pending review of this branch.

## D-032: A missing canvas is flagged, listed, and drawn by the night as a last resort

**Why:** A missing canvas stopped work, and nobody could list which screens were waiting: the link lives in issue text, which Linear cannot filter, and `/packets` withheld `spec-ready`, the only thing the factory reads. Planning also stopped and waited for a pasted link. Now planning writes the brief, adds `needs-canvas` and a `Brief:` line, and moves on. Everything waiting shows in one Design queue. The factory draws when a canvas is all that is missing, at most 2 groups a night. The same-night rule is per rung: `design:screens` draws and builds the same night; `design:journey` and `design:product` get a draft and wait for Zack, because choosing a direction is a human call and a wrong one wastes a night and a revert. Agent-drawn canvases carry `canvas:agent` until he looks. The queue never files an ask (D-031).
**Based on:** User decision (2026-10-31); plan `docs/plans/design-queue-agent-canvas-2026-10-31.md`.

## D-033: The agent does the morning build check

**Why:** UI criteria no test asserts were recorded as `Not eyeballed:` and left for Zack's daily use (MCR-2748). On 2026-11-06, 14 such items across pulse, trim, quoting and mcraygroup-site were waiting, with nobody looking. Now the factory opens each merged screen in a browser (the PR's preview, the repo's `check.url`, or a local server on seed data), screenshots it ~~at desktop and phone width~~ (D-036: at the widths the app sets), compares it with the canvas and the criterion, and records `checked-by-agent` with a link to the screenshots on the issue. ~~Only what looks wrong or cannot be opened (no URL, needs sign-in, a native screen) reaches Zack, as one `other-morning-check` follow-up per run.~~ (Replaced by D-036: a plain defect becomes a Bug; only taste and cannot-open rows reach Zack in that ask.) It never uses a real account, ~~and it never reopens an issue or files a Bug itself~~ (replaced by D-036: it files the Bug for a plain defect). `/factory --check` runs the same pass alone, for the backlog.
**Based on:** The 2026-11-06 agent-system audit; user decision (2026-11-06).

## D-034: Class approval means additive-only, decided by parsing the SQL

**Why:** On 2026-11-06 the ledgers listed 33 chunks `awaiting-apply`. All 33 PRs had merged and all 24 migration files behind them were already in prod, so the count was stale; but the shape of the problem was real: every migration waited for Zack, even ones that only add. `"migration_approval": "class"` now means additive-only: create table (with RLS), add a nullable or defaulted column, create index, create or replace view or function, and RLS changes that only narrow access. Drops, renames, type changes, row updates and deletes, NOT NULL on existing columns, and every grant that widens access stay gated. `scripts/migration-class.mjs` classifies the SQL itself, never the chunk's label, and anything it cannot read is gated. Step 1b now also closes out `awaiting-apply` rows whose PR merged and whose migration is in prod, so the count stays honest.
**Based on:** The 2026-11-06 agent-system audit; user decision (2026-11-06). Concurrency stays at 1.

## D-035: A locked preview is skipped, and a repo may serve test data with sign-in off

**Why:** Pulse's live site, previews and local server all ask for a password, so the morning check marked every Pulse screen `cannot-check: needs sign-in` (2026-11-06 catch-up pass). The check tried the PR preview first and stopped there. Now a URL behind a sign-in the lane may not pass is skipped and the next one is tried. Pulse gained `npm run dev:check`: the local server on 127.0.0.1 with the password off, every real key removed and the local Supabase stack as its only database; it refuses to start against anything else. That is the repo's own test setup, so the check uses it like seed data. A real account or a real password is still never used.
**Based on:** User decision (2026-11-09, "reco" on the recommended local, test-data-only mode).

## D-036: The morning check files the Bug for a plain defect, at the widths the app promises

**Why:** Of the 9 `other-morning-check` asks filed since 2026-11-06, Zack closed none. On 2026-11-19 three of them held about 15 rows: 5 were defects any reader could confirm, one was a taste call, and seven came from a desktop-only app checked at phone width. A flagged row is now objective (content cut off, hidden, overlapping or overflowing; a number in the wrong format; a console error from that page) or taste. For an objective row the agent re-checks on the default branch, looks for a duplicate, and files one Bug per root cause in the epic's `hardening` milestone, at most 5 a pass; the rest are listed on the status update. Taste and cannot-check rows still go to Zack in the one ask. The check takes its widths from `factory.check.widths` and never flags a screen at a width the key leaves out; with none set it keeps 1280 and 390. The objective list stays that short on purpose: a longer one is applied unevenly. The check still never reopens an issue and never uses a real account.
**Based on:** The 2026-11-19 review of `os.factory_asks` and its audit against this repo; user decision (2026-11-19, the trimmed cut).

## D-037: An ask keeps its own row; the weekly review holds only sweep rows

**Why:** Folding asks older than 7 days into one weekly review hid real gates inside a roll-up. On 2026-11-19 four weekly reviews held about 26 items, about 11 of them real gates; the reviews had been open 28 days on average, and Zack had never closed one. Now an ask stays its own row however old it is, and an issue listed in a review can get an ask again. The weekly review carries only the sweep's week-old rows (stale started, merged but open); a week with none files no review. A review whose every listed item is Done, Canceled or has its own open ask is resolved by the factory. Reviews filed under the old rule are not migrated: the next run gives each gate that still stands its own row, and the review closes once nothing in it is left without one. The open count rises for a day or two when that happens. (The weekly review is retired by D-056. An ask still keeps its own row.)
**Based on:** The 2026-11-19 review of `os.factory_asks` and its audit against this repo; user decision (2026-11-19, aged gates keep their own rows).

## D-038: A `gate:human` chunk is built overnight; only the person's step waits

**Why:** The night queue dropped every `gate:human` issue, but the person's step almost always comes after the build: an apply, a sign-in, a phone check. Such an issue also got no ask, because KTD4 files a `human_step` only once the factory parks at the step, and it never built the chunk. So finished-ready work sat idle with nothing in Pulse: on 2026-11-20 Pulse MCR-3585 (gate at the production apply, every blocker merged) was skipped with nine other `gate:human` issues, holding up a nine-issue chain. Now the packet's `Human step:` line says when the step falls. `before merge` and `after merge` chunks are built overnight, land alone, and park at the step with their `human_step` ask filed the moment the build lands; `before build` stays off the night queue, as does `ops`. Nothing else loosens: never merge red, the escalation list keeps its review and its own PR, migrations keep "Migrations go last", and a chunk's own human step is never covered by a standing approval. Packets without the line are read from their `Human gate:` wording; no timing word means `before build`. This narrows D-029's "no `gate:human`" queue rule.
**Based on:** User decision (2026-11-21, "things should still build; Pulse picks up the human part as a to-do the next morning").

## D-039: The night specs small `flow:ship` issues itself

**Why:** Only `/packets` set `spec-ready`, and only from a `/ce-plan` plan, so the night could build nothing else. On 2026-11-21 Pulse had 29 `spec-ready` issues out of about 350 open backlog issues, while about 87 were `flow:ship` (small, reversible: copy, config, contained bug fixes) with `design:none` or `design:tweak`. `rules/build.md` already says `flow:ship` needs no planning, yet only a day session with `/lfg` ever touched them. After D-038 the limit on night work was supply, not gates. Now `/factory` Step 1c, the spec check, runs before the queue read: for each open, unblocked `flow:ship` issue with `design:none` or `design:tweak` (no `gate:human`, `ops`, `deferred`, `needs-canvas`, `canvas:agent`), it reads the issue and the current code, writes a build packet from the issue as written, and adds `tier:mechanical` or `tier:moderate` and `spec-ready`. It skips, with a one-line comment and `sort:needs-answers`, anything already fixed, obsolete, on the escalation list, needing a person, vague, needing a decision, or too big; it never closes or cancels. Caps: 10 specced and 25 read a night, every one recorded in the ledger's `specced`. Specced issues build under the normal rules, nothing loosened. This is the one exception to the packet's grilling rule and to goal mode's "never improvise work". `flow:standard` stays out: it is the next candidate once a few nights of `night_specced` results (built, failed, reverted) are in.
**Based on:** User decision (2026-11-21, approved letting the night spec small `flow:ship` issues itself); MCR-4800.

## D-040: An approval is an ask, never a wizard

**Why:** Applying a prod migration that no standing approval covers was filed as a `procedure`, so it got a wizard. On 2026-11-21 Pulse MCR-3585's grant migration came with a five-stage wizard wrapped around one sentence of approval: Zack had already reviewed everything, and every check the wizard listed (CI, preview, read-only preflight, byte-identical apply, post-apply checks) was agent work. Now a `gate:human` step has a third kind, **approval**: Zack's yes on work an agent built and checked (a migration outside the standing approvals, grants, a change that needs his sign-off). It never gets a wizard. It is a one-line `human_step` ask in Pulse, or a question in the session, carrying the evidence (PR, exact grants or gated statements, each file's md5, the preflight). On his yes in a session the agent applies, checks and merges at once; on his Done in Pulse the next `/factory` run releases the park and applies it in Step 6, only while the file's md5 still matches the approved one. Wizards stay for steps that need his hands: a vendor key, a dashboard, a device, a sign-in. Old `procedure:` lines whose only step is authorizing an apply read as approvals.
**Based on:** User decision (2026-11-21, "No wizards, just to get my review and approval. That can be done in a session or in Pulse.").

## D-041: Every merge that changes a screen gets the agent check, day or night

**Why:** The Morning check looked only at the night's own merges (D-033). In telos, 10 of the 14 PRs that changed a screen between 2026-10-31 and 2026-11-30 were built in day sessions, so none of them got a look. The other screen PRs got none either: telos previews sit behind Vercel sign-in and the repo had no `factory.check`, so the one row the night tried was `cannot-check`. Now every build session outside the factory runs the same per-row steps after each merge that changes a web screen (the repo's `scripts/vercel-ignore.sh` decides what a screen is). It records the result as the Linear comment with screenshots, files the Bug for a plain defect, and tells Zack about taste and cannot-check rows in the session, never in an ask. telos got its way in the same day (`pnpm check:start`: a local test user on seed data).
**Based on:** User decision (2026-12-01, "Yes, add it"), after the 2026-11-30 investigation of why telos had no visual checks.

## D-042: Decisions come in one batch, and merging a green PR is never one of them

**Why:** A count of Zack's hand-driven Claude Code sessions from 2026-10-17 to 2026-12-01 (254 sessions, 1,683 prompts, forks merged, keyword matching, so approximate) found 536 prompts, about one in three, were a short approval or a nudge: "Yes, build it", "merge", "reco", "keep going". Agents offered one choice, waited, then offered the next. 105 of those prompts, in 69 sessions, answered a merge question, though "Merge on green" has been in the core block all along: agents read a day session as needing a fresh go-ahead and listed the merge under "Decision needed" or "Action needed" ("merge it (recommended), or review it first", "use the merge button once Vercel turns green"). Now the exec-brief output style tells an agent to make a choice that is easy to undo, inside the ask and clearly best, and report it in one line; to put every decision that is left in one numbered reply with one closing question, which "reco" settles in full; and never to treat shipping as his step. `rules/build.md` says merge on green is his standing go-ahead in every session and names the only PRs left open for him. The style also gained a list of what an agent never decides alone (corrected and widened in D-043). The core block is untouched, so no repo needs a re-sync; if merge questions keep coming, sharpening its "Merge on green" line is the next step.
**Based on:** User decision (2026-12-01, "The three fixes"), after the 45-day audit of his sessions. The third fix, a finish step for the deck skill, needed no change: the skill has saved numbered PDF versions and updated the folder guide since 2026-10-21, and the asks the audit counted came before that.

## D-043: The merge go-ahead holds only in Zack's own workflow repos, and covers slow CI

**Why:** An audit of D-042 the same day found four faults. (1) The output style loads in every Claude Code session, in any repo, so "merging is his standing request" also read as push, open a PR and merge in a client's repo or a fork. It now applies only in a repo of his that carries the workflow block, and says to ask before pushing or merging anywhere else. (2) Neither file said what to do when CI was still running at the end of a turn, so the agent stopped and he still had to say "merge": the problem D-042 set out to fix. The rule now says to wait in the same turn and merge, or, where the harness cannot wait, to say what the PR waits on and merge it on his next message unasked. (3) The list of PRs that stay open existed in three versions that disagreed; `rules/build.md` now holds the one copy and the style points to it. (4) D-042 said the list of what an agent never decides alone was unchanged, but the list was new, and it left out the escalation list, secrets and deploys, so a one-line loosening of an access rule could pass as "easy to undo". The list now starts from the style's four-way test and names all three. `rules/goal-runs.md` now says interactive confirmations come in one message, which is the only place Codex and Cursor read the batching rule: the output style is Claude Code only, and the core block is still untouched.
**Based on:** User decision (2026-12-01, "Yes, all 3"), after three independent reviews of the day's changes.

## D-044: Caspian's Red Team never sends client work to Codex

**Why:** Client contracts allow the client's information only in AI providers the client has approved in writing, and OpenAI is not on those lists. Caspian told every run to prefer Codex for the Red Team, so a run in a client folder sent a written plan brief to OpenAI. The brief was mostly anonymized but still carried a first name, pricing history and remarks from the client, so anonymizing is not a defense. The Red Team now checks first: a session under a `10_Clients/` folder, or a brief carrying a client's name, people, quotes, prices, process details or data, runs on a fresh Claude subagent and says so in one line; unsure counts as client work. Codex is allowed for client work only when that client's folder guide lists OpenAI as an approved provider. The same test covers the Eng review and any other hand-off in the run, and client work runs Caspian only in Claude Code, since in Codex the whole run goes to OpenAI. Non-client work still prefers Codex for a different model's view. `scripts/caspian-client-red-team-rule.test.sh` guards the wording in both files.
**Based on:** Requested 2026-12-01 after an audit of Codex session logs found the one Caspian brief that had gone out.

## D-045: A procedure gets a wizard only when it needs a script

**Why:** `rules/chunks.md` said "Every procedure gets a wizard" and `/factory` wrote the missing ones each night from the `procedure:` label alone. On 2026-11-19 a Pulse night shift hit a CI step that runs on Zack's real iPhone and failed because the phone was locked. Device setup is a procedure, so the shift wrote a 361-line wizard. On 2026-12-01 it was trimmed under the hands-only rule (the `wizard` skill > Only the steps that need hands), and what was left was still 273 lines: plug in the phone, unlock it, tap Trust, press Enter, then a loop polling `xcrun devicectl`. The hands steps fit in one sentence and he knew them, one was already done and the wizard walked it anyway, and the poll was a read an agent ran from chat the next day. Each use cost him leaving the chat, running a script, pressing Enter three times and reporting back. The rule asked "does this step need hands?" and never "does it need a script?", so a correct trim left a script with nothing worth scripting. Now a procedure gets a wizard only when it is long or unfamiliar: a secret to type silently, several vendor screens to walk, or a value to capture and write somewhere. Hands steps that fit in five lines or fewer with nothing to capture go in the chat message, or in the steps of the Pulse ask when nobody is in the session, and the issue carries `Wizard: none`. The agent runs every check itself and reports; a wizard never polls or verifies what an agent can read (the one exception is a secret the person just typed). A wizard trimmed to hands-only steps is held to the bar again and deleted if it fails. `/factory` Step 3b applies the bar before it writes anything. `scripts/wizard-bar-rule.test.sh` guards the wording. The core block is untouched, so no repo needs a re-sync.
**Based on:** User decision (2026-12-02, "Yes, change rules"), after a post-mortem of the Pulse iPhone CI wizard.

## D-046: A wizard is handed over only once it is on Zack's machine

**Why:** A re-check of the 45-day session audit (2026-10-17 to 2026-12-01) read every session the keyword count had flagged. The "about 7" did not hold as one kind of failure. Four were "No such file": in every one the wizard had merged, but Zack's own folder for the repo was behind GitHub or on an old branch, and the agent handed over a relative `bash scripts/wizards/<file>.sh` (Pulse on 10-30, 11-12 and 11-20, Trim on 11-03). None was an unmerged branch or a worktree path. Six were Zack asking the agent to do a wizard's steps itself; all came before the rules that now stop them (wizards hold only the steps that need hands, 2026-11-03; D-040; D-045). Two were something else: a wizard aimed at the wrong Mac, and a step that really did need his two-factor code. None was a short procedure that needed no script; the iPhone CI wizard behind D-045 surfaced after the audit window. The fix is the hand-off: before any wizard goes to Zack, its PR is merged, the agent fetches and fast-forwards the main checkout when it can and checks the exact file, and hands over the full command from the repo root. When the folder cannot move (another branch, uncommitted work, or another worktree holding the default branch), the agent leaves it alone and hands over `bash <(git show origin/<default>:scripts/wizards/<file>.sh)` from the repo root, the workaround an agent found on 11-12. Pulse asks keep their fixed `wizard` field; their prompt gives the full command.
**Based on:** The issue's own done-when (every real cause gets a rule change), after the audit re-check on 2026-12-02. Easy to undo: three doc files and their guards.

## D-047: The apply batch lands its whole line in one merge

**Why:** Step 6 applied and squash-merged one chunk at a time and never pushed after an apply, because the harness refuses a push after a prod apply. Branch protection is strict in every repo (the default branch must be up to date before a merge), so the first merge left every other PR behind and the batch ended there. That was filed on 2026-10-30 and seen again on 2026-11-23, and on 2026-12-03 a Pulse night landed one migration PR of eight: seven green PRs waited for a day session. Turning strict off would not have been enough. A squashed chunk conflicts with the chunk above it when both edit one file (Pulse, 2026-11-16), and fixing that is a push too. Now every check and every push comes first, then every apply, then one merge of the line's top PR with a merge commit. Each PR in a line already holds every chunk below it, so its green run tested the tree that lands, and GitHub marks the PRs below it as merged because their commits reach the default branch unchanged. What a batch leaves open and not at fault joins the next shift's line, so no person finishes a stack; a chunk whose check, run or apply failed is marked and stays out, with everything stacked on it, until it is fixed. Strict protection, the no-push rule and every approval check stay as they were~~, and so does who may apply by day: a class approval still covers only the end-of-night batch~~ (replaced by D-049: a day session may apply a class-approved migration). The first real use the same day (seven Pulse PRs landed by hand, the old way, in 54 minutes) added four guards: the repo must allow merge commits, a required check that registers late is waited on, a default branch that moves after an apply ends the batch without a doomed merge, and proof comments wait until after the merge so the applies run back to back.
**Based on:** User decision (2026-12-03, "let's change those rules so the line doesn't get slowed down again"), after the Pulse night of 2026-12-02. Easy to undo: rule text and its guard.

## D-048: The morning check's one ask is in plain words, after the agent's own second look

**Why:** On 2026-12-02 the `other-morning-check` ask read "Look at the two Closed for you cards the agent could not open: the phone's Day card and the web's Today card", with steps like "MCR-4891 phone Day card: cannot check (native app). Look at the PR screenshots", each linking a GitHub PR. Zack read it in Pulse's Morning review and did not know what it meant. Four faults: issue IDs and "cannot check (native app)" on the face; no line on what the feature does for him; nothing said the cards could not show up yet, because Auto-close was not switched on; and the agent sent him to PR screenshots it could have compared itself. Now, before a row stays `cannot-check`, the agent compares the PR's own screenshots (the PR body and comments, the issue, the iPhone CI screenshot set) and records `checked-by-agent` when they pass, with no ask. A row whose feature is not live yet is no ask; it goes on the status update as `not live yet: <what turns it on>`. Each step left says, in everyday words, what changed for him, where he will see it, and the one thing to decide; issue IDs, PR numbers and the cannot-check reason move into the links and the prompt. The key stays `other-morning-check`. Day sessions take the same second look and use the same plain words in their closing message (`rules/build.md` > Agent check after merge). Pulse had already dropped plan unit codes from Morning review's titles the same week; this fixes the words the factory writes.
**Based on:** Zack's reading of the 2026-12-02 ask (`os.factory_asks` row fcd80f30) and the Build review brief's standard (plain words, no code talk on the face, agent work done by the agent). Easy to undo: rule text and its guards.

## D-049: A day session may apply a class-approved migration

**Why:** The class approval (D-031, D-034) covered an apply only in the factory's end-of-night batch. "Never mid-shift" guards the night: an apply can make the harness refuse what comes after it, so a shift applies last. The approval rule carried the same limit into day sessions, where it guarded nothing and cost a question each time. On 2026-12-03 a day session landed seven Pulse migration PRs only after asking Zack. Four of the seven were additive, every check it ran was the night's, and each stored md5 matched its file. Now a day session may run Step 6 itself on a line whose every unapplied migration is class-approved, with the same proof: the classifier re-run on the PR's bytes, a green PR that is up to date, a byte-identical apply, the checks before and after, and the md5 match posted. Nothing else widens. A plan approval keeps its own terms, a migration with no standing approval still needs his yes, a chunk whose own human step is the apply is still never covered, and a night shift still applies only in its last batch.
**Based on:** User decision (2026-12-03, "Yes, allow it", to "May a day session apply additive-only database files without asking you first?"). Easy to undo: rule text and its guard.

## D-050: After an apply, the batch may catch up the PR it is merging

**Why:** D-047 left one gap. When the default branch moves between an apply and the merge, every PR in the line is behind it and the merge is refused. The rule was to stop there, so the migrations were live and their code waited for the next night or a day session. On 2026-12-03 another session's merge reached Pulse's default branch 11 seconds before an apply. The batch still stops applying when the default branch moves: applying on a tree no run has tested is what D-047's order of work rules out. But now it may run `gh pr update-branch` on the PR it is merging, wait for the required check on the new head, and merge the part whose migrations are in. GitHub merges the default branch into that PR, so the commits the lower PRs share are unchanged and they still close as merged; `--rebase` is never used, because it rewrites them. A PR that conflicts or goes red after the catch-up does not land, and the batch tries the next PR down, which holds fewer chunks. Nothing is drafted then, because the fault may be in what the default branch brought; the next shift's restack finds the chunk at fault. At most three catch-ups per batch. On Claude Code the harness reads a branch change after a prod apply as a deploy and refuses it. The merge, which is the deploy, already had an allow rule; a catch-up only changes a PR branch, and gets its own allow line next to it. That line is Zack's to add by hand, since an agent never edits its own permission settings, and where it is missing a refused catch-up ends the batch as before. One merge stays the way a line lands: a catch-up per PR costs a full run each, and seven PRs landed that way took 54 minutes that day. In that day session the same command was not refused after an apply, six times.
**Based on:** User decision (2026-12-03: asked "Let the night shift catch a branch up after a database change?", answered "yes"). Easy to undo: rule text, its guard and one allow line.

## D-051: Every repo keeps parked ideas in `PARKING-LOT.md`

**Why:** Zack often has an idea that is good but not for now, and wants it kept so it comes back later. A repo had no place for that. A Linear Backlog issue (the `buildnote` path) needs a project, milestone, priority and flow label, and the night shift specs and builds small backlog issues on its own, so a parked idea filed there can get built. A to-do is for a dated reminder, not an idea. The core block now names one file: `PARKING-LOT.md` at the repo root, made the first time something is parked, one entry per idea with its date, why it was parked and the event that reopens it. Agents never build from it, say once per session when it has entries, and delete an entry once it is taken up (it becomes a Linear issue or the work itself) or dropped. The Work folder already had the same rule for project folders under the name `OPEN-NOTES.md` (two projects use it), but its once-per-session line sat in a rulebook read on demand, not in a guide that loads. It is renamed to match and its rule moves into the Work root guide, so one name covers every project and product. To stay inside the 60-line core, the two "Where things live" path lines became one.
**Based on:** User decision (2026-12-04: "for all projects and products, I need a clear place for parked ideas to sit", called out in each folder's `AGENTS.md`). Easy to undo: two lines in the core block and a re-sync.

## D-052: The full suite runs once a night, not after every merge

**Why:** On 2026-12-05 the account had used 90% of its 3,000 included Actions minutes five days into the month. About 43% of those minutes were the full suite re-running on the default branch after each merge. Strict branch protection already makes every PR test against the current default branch, so that run tested a tree the PR had just tested. Test workflows now drop the push trigger. The full suite runs on an evening schedule that skips a commit already tested green, and on `workflow_dispatch`. `/factory` and `/goal` dispatch it once after their merges, and Red main bisects up to 3 steps (8 merges), since a night's window now holds several merges. Deploys keep their push trigger. A repo whose rollout has not landed is read as before. The cost: a break that PR selection missed now shows up at the end of the night, not right after its merge.
**Based on:** User decision (2026-12-05, "Yes, all 3", to running the full suite on main once a night instead of after every merge). Easy to undo: rule text in `ci.md`, `goal-runs.md` and `/factory`, plus each repo's push trigger.

## D-053: Docs ride together, and a docs-only run bills one minute

**Why:** In the same five days, most paid runs did no real work: a docs PR still paid a minute for each small bookkeeping job, and every ledger, plan, archive and deploy-log note got a PR of its own. telos's classifier also sent a one-file ledger PR (`docs/factory/runs/*.json`) through its 32-minute suite, because it keyed docs on extension. Now a doc tied to a chunk rides in that chunk's PR, and every other doc rides in one docs PR per session or night. Every classifier counts the workflow's own records as docs. The required gate skips itself on a docs-only change: GitHub reports a job skipped by its own `if:` as Success, and a skipped required check does not block the merge, so only the classify job bills. The `paths:` ban stays, because a workflow skipped by a trigger filter leaves its checks Pending. Wizards keep their own early PR, now one minute, because the morning hand-over must point at files on the default branch (D-046).
**Based on:** User decision (2026-12-05, "Yes, all 3", to one docs PR a night and a one-minute docs-only run). Easy to undo: rule text in `build.md`, `ci.md` and `/factory` Step 5, plus each repo's gate `if:`.

## D-054: Related chunks land as one group PR by default

**Why:** Every PR is a full CI run. A batch of unrelated small fixes, like a code audit's, landed one PR per chunk, because grouping covered only a `blocked by` chain. Now chunks from one plan, batch or area group by default, with the same cap (about 4 chunks or ~800 lines). Escalation-list and `gate:human` chunks still land alone. Night-specced issues group by area. So that one stuck chunk does not hold up the rest, a chunk with no chain that stays red after its retry comes off the branch before the merge, and the rest land as a whole PR.
**Based on:** User decision (2026-12-05, "Yes, all 3", to landing related chunks, like an audit's fixes, as one group PR by default). Easy to undo: rule text in `chunks.md`, `/packets` and `/factory` Step 1c.

## D-055: A wizard is written at shift close, for a step the run reached

**Why:** `/factory` Step 3b wrote wizards before the first chunk, from the `procedure:` label, for steps no run had reached yet. A review of the Pulse wizards on 2026-12-01 found only 22% of their stages needed Zack's hands: the rest were checks, queries and confirmations an agent could do, written before anyone knew what the step would look like. Step 3b is gone. A wizard is now written at Step 5 (close), only for a step the run reached and could not do: the agent first does everything around it, lists the stages left, classes each as hands or agent work, and writes a wizard only when at least one stage needs hands and clears the D-045 bar. A single hands step is a line in the ask. A `before build` step is handled the night its issue is next in line with nothing else blocking it, and its ask waits until then. The `procedure:` label is a forecast that writes nothing. Ledger `wizards` rows record the stages cut and why, so the next review can count them.
**Based on:** User decision (2026-12-02, Zack's yes to the agent-does-it-first plan, Part B3). Easy to undo: rule text in `/factory`, `chunks.md`, `/packets` and the packet template, plus its guard.

## D-056: The weekly review is retired, and fewer build questions are filed

**Why:** On 2026-12-19 Pulse showed 19 open build questions and Zack asked for fewer. Four were weekly reviews asking him to "resume, close or reset" started issues, which is agent work under the ask ladder. Two hung on issues labeled `deferred` since, so nothing waited on the answer. One was a renewal due two months later. One asked to add three test files to a chunk's file scope. Four changes: (1) no weekly review is built, and an open one is closed once every gate in it that can be done now has its own ask. Stale issues are named on the `Sweep:` line only. An automatic reset after a week was considered and dropped: a started issue with no PR may be Zack's hand work, and a reset one could be built the same night. (2) A `deferred` issue gets no human step and keeps no ask, except the three keys other work waits on. (3) A step with a `Not before:` date gets no ask until 7 days before it, and one filed earlier is closed. (4) Adding test files for source files in scope is the night's own call: it widens the packet, notes it and goes on.
**Based on:** User decision (2026-12-19, fewer build questions), and a check of the 19 open asks against Linear the same day. Easy to undo: rule text in `/factory`, plus its guards.

## D-057: A key is asked for once per project, then reused

**Why:** On 2026-12-23 Zack said he was being asked for a key on one project every other day. Keys were sent only to GitHub, Vercel or Supabase, which never show a saved value again, and sessions run in worktrees that have no `.env`, so the next job that needed the key asked again. The key asked for that day was a public one that Vercel would have shown. Now `scripts/keys.sh` keeps each key in one git-ignored file in the project's main checkout, reads it from any worktree, refuses to prompt for one already saved, and saves before it sends. `rules/keys.md` lists where to look before asking. The macOS keychain was considered and dropped: sandboxed harnesses cannot read it. `.env` was dropped as the home because frameworks load it on their own. The cost: keys sit in a plain file on each Mac, readable only by his account.
**Based on:** User decision (2026-12-23, "make sure that whenever we ask for keys [...] they are saved for the project and can be reused"). Easy to undo: one script, one rules file and one core line.

## D-058: CI changes are measured, and test selection has to be proved

**Why:** On 2026-12-31 Zack asked what an article on cutting CI cost could teach us, and asked for the answer in every repo. A check of 20 repos over six days found that one repo used about nine tenths of the hosted minutes. Its test selector had picked every unit test in all 30 jobs sampled, so it looked careful and saved nothing, and nobody had noticed because nothing measured it. Our rules already covered most of the article: checks at the right stage, no full run per merge, docs-only skips, one build. Four things were missing, and `rules/ci.md` now has them: measure cost and waiting time together, prove a selector against past bugs, fill a job before adding another, and give a reason for large test additions. `scripts/ci-usage.mjs` prints the two numbers for any repo. The article's third-party skill was considered and not installed, because these rules cover the same ground. Failing a PR over its test line count was considered and dropped: it would push people to cut good tests, so the 400-line rule only asks for a reason.
**Based on:** User decision (2026-12-31, "make sure we're doing this across all projects before we get started"), the survey the same day, and [the article](https://vincent.build/openclaw-ci-cost-reduction/). Easy to undo: one block of rule text, its guards and one read-only script.
