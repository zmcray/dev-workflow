# Source: Rust RFC template and RFC process README

- **Kind:** first-party-product-statement
- **Author / publisher:** Rust project (rust-lang/rfcs repository)
- **Published:** n/a
- **Accessed:** 2026-12-02
- **Durable link:** https://github.com/rust-lang/rfcs/blob/master/README.md and https://github.com/rust-lang/rfcs/blob/master/0000-template.md
- **Read:** directly (full pages, via fetch-and-summarise tool)
- **Supports claim IDs:** strategy-and-decision-records#strategy-doc-004, strategy-and-decision-records#strategy-doc-005

## Method
Process documentation.

## Population / sample
n/a

## Findings
- Template sections: header metadata (feature name, start date, RFC PR, tracking issue), Summary, Motivation, Guide-level explanation, Reference-level explanation, Drawbacks, Rationale and alternatives, Prior art, Unresolved questions, Future possibilities.
- Unresolved questions is split three ways: resolve before merge, resolve during implementation before stabilisation, and out of scope for later. So an open item is classified by when it must close.
- Process: pull request opened; labelled to a sub-team which assigns a member; discussion in the PR; a sub-team member proposes a final comment period with a disposition (merge, close, postpone), requiring sub-team sign-off; the period lasts ten calendar days; outcome is merged (active) or closed. Each accepted RFC gets a tracking issue. Postponed RFCs are closed with a label and may be reopened.
- An owner exists (assigned sub-team member) and a timebox exists only for the final comment period; discussion itself has no fixed deadline. The page does not use the terms shepherd or champion.

## Limitations
Software-governance process of one large open source project.

## Notes
Mechanism turning an open question into work: tracking issue per accepted proposal; unresolved questions tagged by the phase that must resolve them.
