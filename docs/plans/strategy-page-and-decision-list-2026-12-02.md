# Strategy page and decision list: the standard for digital products

- **Created:** 2026-12-02
- **Flow:** design (the build that follows may touch a migration)
- **Tier:** not set; each follow-up gets its own
- **Linear Project:** Workflow
- **Linear Issue:** none named here; the follow-up issues carry a link to this file
- **Task:** Decide what the deeper strategy for each product is, where it lives, and how its gaps become scheduled work. Research and shaping only. Nothing is built by this change.
- **Status:** Approved by the owner in session on 2026-12-02. Revised the same day on his correction: a gap is a task, not a record in the decision log. Revised on 2026-12-04 on his call: the short page may run to 1,200 words (about two pages), not 600, and has no fixed count of principles. Items under "Session picks" were not confirmed by him.
- **Research decision:** extend. New topic `strategy-and-decision-records`, claims `strategy-doc-001` to `strategy-doc-010` (`docs/research/topics/strategy-and-decision-records.md`).

## The answer

There is no long strategy document. A product's strategy is three things:

1. **The short page.** One file in the repo, 1,200 words or fewer (about two pages), eight fixed parts, and as many principles as the product has decided, one line each. Decided in the build review requirements document; the owner raised the cap from 600 words and dropped the "three to five" principle count on 2026-12-04.
2. **The decision list.** The product's decisions in the decision log in the shared database. This extends the log that today holds only firm and operating-system decisions to hold decisions on everything.
3. **A deep dive.** A file in the repo, written only when one section outgrows a paragraph (pricing, a market study, the science behind a product).

A strategy question with no answer yet is a **gap**. A gap is a task, not a decision. It is pulled into the weekly plan when priorities call for it, and its answer is then logged as a decision. No new ritual, no second task list.

## Scope

- **Digital products only**, internal and customer-facing. Non-digital ventures are deferred (owner, 2026-12-02). What was found for them is filed as `strategy-doc-009` and nothing is built on it.
- The short page's eight parts and its 1,200-word limit (600 until 2026-12-04) are settled elsewhere and are not reopened here.
- This is the standard and the follow-up list. It changes no rule, template, tool or table.

## Why not a long document

- The published formats agree on what a strategy should cover, about 17 sections for a product with customers (`strategy-doc-001`). None of them sets a length, and what keeps them short is saying no in writing, not a template (`strategy-doc-003`).
- Nothing found shows a long file gets kept current. The one measurement of stale documentation is about code references, which stayed wrong for years (`strategy-doc-006`).
- The one controlled study of context files for coding agents found no real gain in finished tasks and about a fifth more cost. A repository overview did not help an agent find the right files (`strategy-doc-007`). It tested coding, not planning, so it is a caution, not a verdict.
- The owner's own evidence: a rule put product decisions in a file per repo and no repo has the file. A living list of open questions kept in a file had 12 of 17 still open ten weeks after the days set to decide them. The one that closed was closed when he was asked a direct question (`strategy-doc-010`).
- So the long document is replaced by a checklist that shows what is unanswered, a decision log that holds the answers, and a weekly pass that puts the next gap in front of him as work.

## The three parts

| Part | What it holds | Where | Size | Who writes |
|---|---|---|---|---|
| Short page | The eight answers, as they stand today | A file at the repo root | 1,200 words or fewer (about two pages) | An agent drafts; the owner approves a shift in direction |
| Decision list | Every decision made for the product, proposed or settled | The decision log in the shared database, filtered to the product | One record per decision | An agent proposes a record; only the owner settles one |
| Deep dive | One section that needs more than a paragraph | `docs/strategy/` in the repo, linked from "Go deeper" | As long as it needs | An agent, on request |

Requirements documents stay as they are. Each still has its own decision log for the feature it describes. A decision there that changes the product's direction is also recorded in the product's decision list.

## The checklist

The checklist is what a full strategy covers. It is not a document to fill in. Each item is a question. Its answer lives on the short page or as a decision in the decision list.

"Needed by" is the stage by which a question should be answered or marked not needed. A question with no answer when its stage arrives is overdue, and the weekly pass ranks overdue gaps first.

Stages: **Idea**, **Building**, **First outside user**, **Charging**, **Growing**. An internal product stops at Building.

### Core, for every product

| # | Item | Answer lives | Needed by |
|---|---|---|---|
| 1 | What we are building and why | Short page | Idea |
| 2 | Who it is for | Short page | Idea |
| 3 | How we reach them | Short page | First outside user |
| 4 | What we are doing | Short page | Building |
| 5 | What we are not doing | Short page | Idea |
| 6 | Principles | Short page | Building |
| 7 | How we will know it works | Short page | Building |
| 8 | Go deeper | Short page: links, and the count of gaps | Always |
| 9 | What could stop us, and when we would quit | Decision list | Building |
| 10 | The decision list itself | Decision list | Always |

### Added for a product with customers

| # | Item | Answer lives | Needed by |
|---|---|---|---|
| 11 | Proof of the problem | Decision list, deep dive if long | Building |
| 12 | What they use today | Decision list | Building |
| 13 | Positioning: why this and not that | Decision list | First outside user |
| 14 | Channels | Decision list | First outside user |
| 15 | Launch | Decision list | First outside user |
| 16 | Trust: privacy, terms, store rules | Decision list | First outside user |
| 17 | Support | Decision list | First outside user |
| 18 | Why we win: what is hard to copy | Decision list | Charging |
| 19 | Money in and out | Decision list, deep dive if long | Charging |
| 20 | Pricing | Decision list, deep dive if long | Charging |
| 21 | Keeping customers | Decision list | Growing |
| 22 | What we must be good at | Decision list | Growing |

### An internal product

- Items 11 to 22 do not apply.
- Item 3 (how we reach them) is written as "Not needed: the owner is the only user."
- Item 2 stays. The user is the owner, and the answer is the job it does for him, how often, and what he does today instead (`strategy-doc-002`).
- Item 7 is measured in time saved, how often it is used, and whether he acts on what it shows.

Where this comes from: items 1 to 8 are the short page. Items 9 and 11 to 22 are the merged list in `strategy-doc-001`, less the sections the short page already covers. Items 16 and 17 are additions that no format lists; the stages and the split into core and additions are judgment, not sourced.

## A gap is a task. An answer is a decision.

Every checklist question is in one of four places:

- **Answered.** A settled decision. The owner said yes to the exact wording. It is never edited after that. A change of mind is a new record that replaces the old one.
- **Proposed.** A draft decision. An agent has done the work and written an answer, and it waits for the owner's yes. The decision log already has this state.
- **A gap.** No decision exists. Nothing is stored for it. A product's gaps are its checklist less its decisions, worked out fresh each week.
- **Not needed.** A one-line decision that says why. It can be replaced later.

A gap becomes a task when the weekly pass pulls it. The owner picks the task up or not, by priority and objective, like any other work. A gap that is not pulled stays a gap. Nothing is filed to remember it, because the checklist already shows it.

Why gaps are not records in the decision log (the owner's correction, 2026-12-02): a decision is something decided. Work that has not been done is a task, and the task system already ranks work against objectives. A stored list of open questions was tried in a file and stalled (`strategy-doc-010`).

## What a task for a gap carries

| Field | Why | Borrowed from |
|---|---|---|
| The question, in one sentence | So it can be answered | The inline marker that replaces a guess (`strategy-doc-004`) |
| Why it matters | So it can be ranked | The decision template's impact line |
| The options, the agent's lean and the evidence | So the owner decides, not researches | The decision template; decision records |
| What it needs from the owner | So the step is plain: a call, a customer talk, a number | Test cards and assumption tests |
| The product and the checklist item | So the answer lands in the right place | New |
| The objective or key result it serves, if any | So it can take a deep-work slot | The owner's planning rules |
| How hard the answer is to undo | So easy calls move fast | Already in the decision log |

As a task:

```markdown
**Decide:** Do we charge per seat or per workspace?
**Why it matters:** Sets the price page and the billing build.
**Options:** A. Per seat. B. Per workspace. C. Free until 3 seats.
**Agent's lean:** B. Two of three people asked said they buy for a team.
**Needs from you:** One more customer talk, then the call.
**Product and item:** <product>, 20. Pricing.
**Serves:** <objective or key result, or none>
**Hard to undo:** Medium. Early customers keep their price.
```

## What a decision carries

What the decision log carries today: the title, the decision, why, the options turned down, how hard it is to undo, what would make us revisit it, the date, and the record it replaces. Two things are added: the product, and the checklist item it answers, if any.

## Where each part lives, and why

- **Words stay in repo files.** The short page and the deep dives are prose. Files are where prose is reviewed line by line, where every coding tool can read it with no setup, and where git keeps the history (`strategy-doc-008`).
- **Decisions go in the decision log in the shared database.** It already has what a decision needs: a draft state, settling by the owner alone, replace-not-edit, a note on how hard it is to undo, and a trigger to revisit. It holds no product decisions today (`strategy-doc-010`). Extending it means one place to ask "what has been decided, for any product", and the gaps fall out as what is missing. The owner's words: it is "decisions on everything", not only the firm's.
- **Gaps are work, and work goes through the weekly plan** and the task list it already feeds.
- **Not the issue tracker's documents.** They attach to a project and keep history, but have no typed fields, so a decision's state cannot be sorted or counted there. Issues stay the home of build work (`strategy-doc-008`).
- **Not the wiki product.** Decided by the owner on 2026-12-02 ("definitely not"). The check held up: it is frozen as read-only in his setup, its newer features sit behind plan gates its own pages disagree on, its export cannot rebuild a workspace, and meeting transcripts already reach agents through the meeting recorder's own connector (`strategy-doc-008`).

The rule that product decisions live in a decisions file in each repo is replaced by this. That rule is itself a recorded decision, so the replacement is the owner's to settle (follow-up 6).

## How gaps become work

The owner's rule (2026-12-02): gaps become work as part of building the weekly plan. An agent runs a pass. It knows where each product stands and what the priorities are, and it pulls the right items into his task list, in open work slots.

1. **When.** Each week, while the weekly plan is drafted.
2. **What it reads.** For each active digital product: the short page, the decision list, the product's stage, and the checklist for its type. Then the cycle's objectives and key results.
3. **What it works out.** The gaps: checklist questions with no decision. Which are overdue for the product's stage, which come due at the next stage, and which proposed decisions still wait for a yes.
4. **How it ranks.** Products that serve this cycle's objectives first. Then overdue before upcoming. Then hard to undo before easy.
5. **The agent goes first.** Anything an agent can do, it does before the plan is drafted: the research, the options, the lean. Agent work is never filed as a task or a card.
6. **What reaches the owner.** Only what needs him: make the call, talk to a customer, set a price. Each becomes a task that carries the fields above, so he can answer it from the task alone.
7. **Where it lands.** In the proposed week, in open work slots. A task tied to an objective or key result may take a morning deep-work slot. Any other goes to the afternoon or stays loose. The number of tasks is set by the open slots, not by a fixed cap.
8. **He approves the week** as he does today, and picks a task up or not. A task he drops is closed, not carried. The gap is still on the checklist, and the next pass weighs it again.
9. **When he answers.** The answer is logged as a decision in his words, and he settles it. If it changes one of the eight answers, the short page is updated in the same change. If it creates build work, that becomes an issue as usual.
10. **Nothing is tracked twice.** The checklist shows the gaps. The decision log holds the answers. Tasks exist only for the week they are scheduled in.

## Agent access

- **Read.** An agent can list a product's decisions and its gaps (the checklist less the decisions), and read the short page, through the same connector it uses for the rest of the operating data. Built in follow-up 1.
- **Write.** An agent places tasks through the existing tools for the week. It proposes a decision through the decision log's existing draft function. It never settles one. Settling is the owner's yes to the exact wording, recorded with what he said.
- **Undo.** A placed task is removed like any other change to the week. A draft decision is withdrawn with a reason. A settled record is not edited or deleted; it is replaced by a new one that points back to it.
- **Log.** Every decision carries who wrote it and from what source. Tasks the pass places are logged like every other change to the week.

## Session picks, not confirmed by the owner

- **The shape itself** (no long document; page, list, deep dive). He restated it and built on it without objecting, so it is taken as accepted.
- **This file's home**: the workflow repo, because the standard applies to every product.
- **The five stages** and which item is needed by which.
- **Items 16 and 17** (trust, support), which no published format lists.

Confirmed since: the first two products to run it are Pulse (internal) and a second product with outside users, chosen by the owner.

## Design questions for the build

1. **How a decision is logged when the owner answers from the app, not in a session.** Today only a session he is present in writes to the decision log.
2. **How a decision is tagged** with its product and checklist item: a new level and field, or the record's existing metadata.
3. **One source for a product's type.** The requirements template and the project registry each record internal or external today. Pick one.
4. **Which products the pass covers.** "Active" needs a definition from the registry's stage.
5. **The stage field.** Where a product's stage is stored and who moves it.
6. **How the short page learns the count** of gaps for "Go deeper" without an agent editing the file every week.

## Follow-up build work

In order. Each becomes its own issue; none is started by this change.

1. **Decision log covers products.** A product on the record, the checklist item it answers, and a connector read of a product's decisions and gaps. Small and additive. If it needs a migration, that gets the full review and its own change.
2. **The weekly strategy pass.** Added to the weekly planning routine: read, work out the gaps, rank, do the agent's part, place the owner's tasks in open slots.
3. **The standard becomes a rule.** A strategy rule in `rules/`, the checklist as a template, and the task and decision bodies as templates. The requirements tool reads the decision list and writes direction-level decisions to it. Kickoff writes the first short page and reports the product's gaps.
4. **First two products.** Propose the decisions already made for Pulse and the second product, for the owner's yes, and report each one's gaps.
5. **The decision list and the gaps shown in Pulse.** Already on the later shelf of the build review requirements document, waiting on this file.
6. **Replace the decisions-file rule.** A recorded decision for the owner to settle, then the wording change where the rule is written.

## Notes for the short page's owner

The short page belongs to the build review requirements document. Nothing here changes its eight parts. Four things for that document to pick up:

- "Go deeper" shows the count of gaps and links to the decision list.
- An internal product may write "Not needed" under "How we reach them".
- The requirements tool looks for `STRATEGY.md` at the repo root and for "tracks". Naming the short page that way, and treating the key features in part 4 as the tracks, makes the tool work with no change.
- A product's type should come from one source (design question 3).

## Evidence

All claims are in `docs/research/topics/strategy-and-decision-records.md`. The topic lists what the evidence does not prove. In short: no source shows that any strategy format improves outcomes, five formats were read only in summary, the stages and the core-plus-additions split are judgment, and the owner's own stalled list is one case.
