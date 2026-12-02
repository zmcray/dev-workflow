# Topic: strategy and decision records

- **Status:** active
- **Last reviewed:** 2026-12-02
- **Owner:** whoever owns the strategy standard (`docs/plans/strategy-page-and-decision-list-2026-12-02.md`, later the rule that replaces it)

## Scope

What one founder, running many small software products built mostly by coding
agents, needs in a product's strategy beyond its requirements documents: which
sections, how an unanswered section is tracked and turned into work, and where
the record should live so agents can read, write and undo it.

Covers: published strategy and planning formats, published decision-record
formats, the vendors' own documentation for four candidate homes (files in the
repository, the owner's own database, the issue tracker, a wiki product), one
controlled study of context files for coding agents, one study of stale
documentation, and one first-party check of the owner's systems.

Does not cover: whether any of these formats makes a product more likely to
succeed (no source measures that), teams larger than one person, or a design
for non-software ventures (`strategy-doc-009` records what was found; nothing
was built on it).

How the sources were read matters here. Every web page was read through a tool
that fetches and summarises, so field lists are second-hand to that degree.
Five formats were reached only through other people's summaries. Each card says
which.

## Findings

### strategy-doc-001

- **Claim:** The sections that recur across published strategy and planning
  formats, for a product with customers, merge into 17: (1) situation or
  diagnosis, (2) vision, (3) target customer and their problem, (4) where to
  play and where not to, (5) value proposition and positioning against the
  alternative, (6) how to win, the hard-to-copy advantage, (7) delight and
  margin logic, (8) guiding policies or principles, ranked, (9) solution and
  scope, (10) business model: pricing, revenue, costs, (11) channels, sales
  motion, launch, (12) capabilities and management systems, (13) coherent
  actions, prioritised, (14) measures and success criteria, including
  retention, (15) obstacles and risks, (16) assumptions and open questions,
  (17) governance: version, last reviewed, how amended.
- **Confidence:** medium (low for the parts that rest only on summaries, named
  under Disagreement)
- **Scope:** Formats written for companies and teams. None was written for a
  solo founder or for products built by agents. The merge is this corpus's
  reading; no source publishes this list.
- **Evidence:** `rumelt-secondary`, `lethain-eng-strategy`,
  `cagan-product-strategy`, `martin-strategy-cascade`,
  `playing-to-win-secondary`, `salesforce-v2mom`, `lean-canvas-summary`,
  `business-model-canvas`, `moore-positioning-summary`, `biddle-dhm-secondary`,
  `amazon-pr-faq`, `spec-kit-templates`, `gtm-tunguz`, `yc-growth-ama`
- **Disagreement:** None between formats on what belongs; they differ in what
  each leaves out. Five formats were read only through summaries (Rumelt, the
  Playing to Win method, Moore's positioning statement, the delight, hard to
  copy and margin test, and Lean Canvas), so sections 6, 7 and parts of 5 are
  weaker than the rest.

### strategy-doc-002

- **Claim:** For a product used only by its owner, the customer-and-money
  sections have nothing to say: customer segmentation, positioning against
  competitors, channels, sales motion, launch, pricing, revenue and margin, and
  the hard-to-copy advantage. What remains is diagnosis, purpose, guiding
  policies, the scope fence, actions, measures, obstacles, open questions and
  review. "How to win" becomes "why this beats doing it by hand or buying a
  tool", and measures become time saved, how often it is used, and whether the
  owner acts on it.
- **Confidence:** low
- **Scope:** An inference. The three-part engineering strategy form (diagnosis,
  policies, actions) and guidance for internal platform teams support the
  shape; no source lists the sections of a strategy for a tool with one user.
- **Evidence:** `lethain-eng-strategy`, `thoughtworks-platform-teams`
- **Disagreement:** The platform-team guidance says to treat internal users as
  named customers and apply product discipline. That argues against dropping
  "who it is for" altogether, and the claim keeps it.

### strategy-doc-003

- **Claim:** No format read sets a length. What keeps a strategy short in
  these formats is exclusion and forced trade-offs: pick a few things and
  drop the rest in writing; a policy with no trade-off is suspect, and choices
  a team can make locally stay out; ranked values and methods force an order;
  unchosen pitches are dropped with no backlog; out-of-scope items are listed,
  and added complexity must be justified.
- **Confidence:** medium
- **Scope:** What the formats instruct. No source measured whether these
  instructions keep documents short in practice.
- **Evidence:** `cagan-product-strategy`, `lethain-eng-strategy`,
  `salesforce-v2mom`, `shapeup-betting-and-backlogs`, `spec-kit-templates`,
  `rumelt-secondary`
- **Disagreement:** Lean Canvas is one page by design, a limit set by the
  form itself (`lean-canvas-summary`, summary only). One insider account gives
  10 to 20 pages for a large design document and 1 to 3 for a small one
  (`google-design-docs`); that is a design document, not a strategy.

### strategy-doc-004

- **Claim:** Published decision and unknown-tracking formats carry these
  fields between them: the statement of the unknown, a status, an owner, a
  decide-by date, the options, what would settle it (a test and a success
  measure set in advance), the result, and the action taken. No single format
  carries all of them:

  | Format | What it carries |
  |---|---|
  | Architecture decision record (two templates) | Title, context, decision, status (proposed, accepted, superseded), consequences; one adds date, deciders, options, outcome and how it will be confirmed. No deadline. |
  | Decision template with driver and approver | Status, impact, driver, approver, contributors, informed, due date, options with pros, cons and cost, action items each assigned to a person, outcome. The only format with an owner and a due date together. |
  | Open-source change proposal process | Unresolved questions sorted by when they must close: before merge, before the feature is stable, or later. An assigned owner, a ten-day final comment period, a tracking issue. |
  | Specification kit for coding agents | An inline marker with the specific question in place of a guess. Planning may not start while a marker remains. No owner, no date. |
  | Test card and learning card | Hypothesis, test, measure, threshold; then observation, insight, action. |
  | Assumption test | The assumption, its category, the test, success criteria set before the test, the result, the action. |

- **Confidence:** medium
- **Scope:** What the templates contain. Not evidence that any field improves
  decisions.
- **Evidence:** `nygard-adr`, `madr-template`, `atlassian-daci-template`,
  `rust-rfc-process`, `spec-kit-templates`, `spec-kit-spec-template`,
  `strategyzer-test-and-learning-card`, `producttalk-assumption-testing`
- **Disagreement:** A person and a date on the learning card appear only in a
  summary that was not verified. The marker in the specification kit was
  checked in the repository itself.

### strategy-doc-005

- **Claim:** The formats that turn an unknown into scheduled work do it one of
  four ways: assign the work needed before the decision to named people, with
  a due date; give the open item an owner and a fixed closing window; block the
  next phase until no marker remains; or rank unknowns by importance and by
  how weak the evidence is, and test the top ones on a fixed rhythm (weekly
  customer interviews, a review every three or four interviews, one betting
  session per six-week cycle). Only one source gives a rhythm for the strategy
  document itself: check its effect about two months after rollout and update
  it at least once a year.
- **Confidence:** medium
- **Scope:** Team processes. None is described for one person plus agents.
- **Evidence:** `atlassian-daci-template`, `rust-rfc-process`,
  `spec-kit-templates`, `producttalk-assumption-testing`,
  `producttalk-opportunity-solution-tree`, `shapeup-betting-and-backlogs`,
  `lethain-eng-strategy`, `linear-method`, `linear-method-introduction`
- **Disagreement:** The issue tracker vendor's method pages say to decide and
  move on and to keep direction visible with progress, and give no rhythm. A
  claim that a short plan should be reviewed monthly could not be traced to a
  source and is left out.

### strategy-doc-006

- **Claim:** The one measurement of stale documentation found is about code,
  not strategy. Across more than 3,000 projects on a public code host, 28.9% of
  the most popular held at least one outdated reference to code in their
  documentation on the day measured, 82.3% (658 of 800) had held one at some
  point, and an outdated reference stayed about 4.7 years before it was fixed
  (4.2 years in one large company's projects). One insider account of design
  documents at a large company says authors often do not update them and
  changes pile up in amendments linked from the original. No study of how
  often strategy documents are read or updated was found.
- **Confidence:** medium for the measurement; low as a statement about
  strategy documents
- **Scope:** Open-source READMEs and wikis; one engineer's account.
- **Evidence:** `tan-outdated-docs-study`, `google-design-docs`
- **Disagreement:** none

### strategy-doc-007

- **Claim:** In the one controlled study found, a context file in the
  repository did not change how often a coding agent finished its task by a
  significant amount (files written by an agent: about 0.5% and 2% worse on two
  benchmarks; files written by developers: about 2.4% better; none
  significant), and it raised cost by roughly a fifth (20 to 23% for
  agent-written files, up to about 19% for developer-written). Agents did
  follow the files. A repository overview did not help an agent find the right
  files sooner. With all other documentation removed, agent-written files
  helped by about 2.7%. The authors advise writing by hand only what the
  repository does not already say.
- **Confidence:** medium
- **Scope:** Bug fixes and features in Python repositories, one run per task,
  wide intervals. It did not test strategy, planning or product choices.
- **Evidence:** `arxiv-2602-11988-full-paper`
- **Disagreement:** none found; this is a single study. The last 3,000
  characters of the paper were not read.

### strategy-doc-008

- **Claim:** The four candidate homes differ like this, on the vendors' own
  documentation plus the accounts noted:
  - **Files in the repository.** Every coding tool reads and writes them with
    no setup. Git gives full history, revert and review by line. Queries
    across files are weak. (No card: these are properties of plain files
    under git.)
  - **The owner's own database.** The best structured queries and links.
    History and undo exist only as far as the owner builds them. Long prose is
    hard to review as row changes. Agent frameworks do store decision logs as
    database rows; no source shows rows beating prose for strategy, and none
    covers assumptions.
  - **The issue tracker (Linear).** Documents attach to a project or an
    initiative, nest five levels, and keep version history, with a checkpoint
    for each agent edit. An official hosted connector reads and writes them.
    No typed fields on documents were found, so a decision's state cannot be a
    column there. Its method pages do not say where strategy should live.
  - **A wiki product (Notion).** Strong databases, a hosted connector, and a
    meeting transcriber released on 2026-12-01 whose transcripts reach
    connected agents. Version history is 7, 30 or 90 days by plan. The
    Business plan is listed at 20 per seat per month. The vendor's own pages
    disagree on which plan includes the transcriber and agents. Database
    queries are capped near 3 per second and a request at 500 KB and 1,000
    blocks. Export turns some blocks into raw HTML, includes only the current
    database view, and cannot be imported to rebuild a workspace. Two
    independent accounts of leaving it report lossy export and rate limits.
  - **Meeting transcripts.** A meeting recorder (Granola) offers its own
    hosted connector with transcript search on paid plans, so transcripts do
    not depend on the wiki.
- **Confidence:** medium for the documented features; low for how well any
  home works in practice
- **Scope:** Vendor pages as they stood on 2026-12-02. Prices and plan gates
  change.
- **Evidence:** `linear-documents-docs`, `linear-initiatives-docs`,
  `linear-projects-docs`, `linear-mcp-server-docs`, `linear-pricing`,
  `linear-changelog-2026`, `linear-method-introduction`,
  `notion-mcp-overview`, `notion-pricing`, `notion-release-notetaker`,
  `notion-releases-2026`, `notion-request-limits`, `notion-export-help`,
  `notion-ai-meeting-notes-help`, `notion-custom-agents-help`,
  `notion-mcp-hidden-upsell-reports`, `corporatethings-notion-to-markdown`,
  `fortrabbit-notion-to-markdown`, `kabra-claude-notion-mcp`,
  `granola-mcp-docs`, `granola-pricing`, `granola-public-api`,
  `agno-decision-log`
- **Disagreement:** One practitioner account describes a working setup that
  pairs a coding agent with the wiki's connector (`kabra-claude-notion-mcp`).
  It is a how-to, not a report of running a business on it. No first-hand
  account was found of a solo founder using the wiki as the main record for
  agents.

### strategy-doc-009

- **Claim:** For ventures that are not software, published plan lists add
  sections software formats lack, and no source unifies the two. The
  government small-business guide lists eight sections for a traditional plan
  and nine for a lean one. A university guide for opening a rural grocery adds
  site, lease, equipment, licences, supplier terms, store-level sales and
  opening capital. For a publication no single credible list was found: one
  source defines a content mission as audience plus information plus benefit,
  and one platform describes a four-stage funnel.
- **Confidence:** low
- **Scope:** Recorded, not applied. The standard covers software products
  only.
- **Evidence:** `sba-business-plan`, `sba-market-research`,
  `rural-grocery-startup-guide`, `ghost-publication-guides`,
  `orbit-content-mission-statement`
- **Disagreement:** none; coverage is thin. The grocery guide is from 2014 and
  only its contents list was read. Trade-association sources were not reached.

### strategy-doc-010

- **Claim:** In the owner's systems on 2026-12-02: no product repository had a
  strategy file or a decisions file, although a standing rule put product
  decisions in one; each requirements document kept its own decision log with
  nothing gathering them per product; the shared decision log held 51 rows,
  none for a product, and already had a draft state, owner-only settling,
  supersede-not-edit, a reversibility note and a revisit trigger; a living
  list of decision forks kept in a file had 12 of 17 dated forks still open
  about ten weeks after the days set to decide them, and the one fork that was
  locked was locked when the owner answered a question put to him directly.
- **Confidence:** high for the counts; low for any cause read into them
- **Scope:** One person's systems on one day.
- **Evidence:** `first-party-systems-2026-12-02`
- **Disagreement:** none

## Product implications

Judgment, not evidence. The standard that rests on this topic is
`docs/plans/strategy-page-and-decision-list-2026-12-02.md`.

- A long strategy document is the wrong container. The formats agree on what
  to cover (`strategy-doc-001`) but nothing shows a long file gets kept
  current (`strategy-doc-006`) or helps an agent (`strategy-doc-007`), and the
  owner's own file-based list went undecided (`strategy-doc-010`). A short page
  plus a list of decisions covers the same ground in a form that can be
  queried.
- An unanswered question should be named, never left as a blank
  (`strategy-doc-004`, the marker). The owner's correction on 2026-12-02:
  naming it is the checklist's job, and the work to answer it is a task, not a
  record in the decision log. The task borrows the useful fields: what it
  needs to be settled (the test card), who moves next (the driver-and-approver
  template), and how soon it is needed (the change proposal process, here a
  product stage). Only the answer is a decision.
- Decisions belong in the database and words in files (`strategy-doc-008`,
  `strategy-doc-010`): the decision log already has the states and the rules,
  and files are where prose reviews well.
- Gaps should enter the plan the owner already makes each week, as tasks
  ranked against his objectives, not as a new ritual or a second list
  (`strategy-doc-005`, `strategy-doc-010`). The stalled file-based list is the
  case against storing open questions as records of their own.
- The stages a product moves through, and the split into a core list plus
  additions for products with customers, are this corpus's judgment. No source
  supplies them.

## What this does not prove

- That any format, field or rhythm improves outcomes. No source measured it.
- That the 17 sections are complete. Five of the formats behind them were
  read only in summary, and the list of what an internal product drops is an
  inference.
- Anything about strategy documents going stale. The one measurement is of
  code references.
- That strategy context does or does not help an agent plan. The one study
  tested coding tasks.
- That the wiki product fails as a main record for agents. No first-hand
  account either way was found. The case against it here rests on plan gates,
  export limits and the owner's existing setup.
- Why the file-based fork list stalled. It is one case with no comparison.
- Not verified: the issue tracker's document size limit and export fidelity;
  the wiki connector's tool names and markdown fidelity; the transcriber's
  price; whether an agent's edit there can be undone one at a time.

## Triggers for further research

- Two products have run the standard for one full cycle: count how many gaps
  closed and how many of the tasks the weekly pass placed were done.
- A study appears on strategy-document upkeep, or on context for agents doing
  planning work.
- A vendor adds typed fields to documents, or changes a plan gate named in
  `strategy-doc-008`.
- Non-software ventures are brought into scope: extend `strategy-doc-009`
  first, starting with the sources that were not reached.
- A section of the checklist is disputed and rests on a summary-only format:
  read the original before deciding.
