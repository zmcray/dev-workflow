# Source: Documenting Architecture Decisions

- **Kind:** first-party-product-statement
- **Author / publisher:** Michael Nygard, Cognitect blog
- **Published:** 2011-11-15
- **Accessed:** 2026-12-02
- **Durable link:** https://cognitect.com/blog/2011/11/15/documenting-architecture-decisions
- **Read:** directly (full page, via fetch-and-summarise tool)
- **Supports claim IDs:** strategy-and-decision-records#strategy-doc-004

## Method
Practitioner essay proposing a lightweight record per architecturally significant decision.

## Population / sample
n/a (opinion/practice description).

## Findings
- Fields: Title (short noun phrase with a sequential number), Context (neutral statement of competing forces), Decision (active voice, "We will..."), Status, Consequences (positive, negative, neutral).
- Statuses named: proposed (stakeholders have not agreed), accepted (agreed), deprecated or superseded (a later record replaces it and should be referenced).
- A record may exist while the decision is still open: it is marked proposed until agreement.
- One record per significant decision, one to two pages, numbered sequentially and never reused, stored in the repo (doc/arch/adr-NNN.md). Reversed decisions are kept and marked superseded, not deleted.
- No owner or decide-by date field is prescribed.

## Limitations
Single author's practice, no evidence of effectiveness. Read through a summarising fetch tool, not verbatim.

## Notes
Basis for the "append-only log with status" pattern. Open decision = status proposed.
