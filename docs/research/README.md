# Research corpus

The evidence layer for the workflow itself, kept separate from plans and
rules. Plans and rules cite this corpus by claim ID instead of repeating its
prose. The rules for every repo's corpus are in `rules/research.md`; this file
only says how they apply here.

This repo is public. A source card never holds a secret, a client's name,
people, prices or data, or a private number from a product.

## Structure

```text
docs/research/
├── README.md     # this file
├── INDEX.md      # map of topics, coverage and open gaps; start here
├── topics/       # cross-source syntheses with stable claim IDs
├── sources/      # one evidence card per source
└── templates/    # the required topic and source-card shapes
```

The dated notes at the top level of this folder (`2026-08-state-of-practice.md`
and the others listed in `INDEX.md`) were written before the corpus had this
shape. They stay where they are and keep their names. New research goes in
`topics/` and `sources/`.

## Vocabulary

- **Source.** One piece of evidence: a paper, a vendor's own documentation, a
  practitioner's account, a first-party observation. One card in `sources/`.
- **Kind.** How the source was produced: `telemetry`, `experiment`, `survey`,
  `qualitative`, `literature-review`, `first-party-product-statement`,
  `vendor-research`. Never mixed without saying so.
- **Read.** Every card says whether the source was read directly, in part, or
  only through a summary. A summary-only card is weak evidence and a topic
  says so wherever it leans on one.
- **Topic.** A synthesis of sources into bounded findings, each with a stable
  claim ID, a confidence and a scope.
- **Claim ID.** A stable name for one finding (for example
  `strategy-doc-004`). Never renumbered once cited. A claim that stops being
  true is marked superseded, not deleted.

## Contributing

1. Search `INDEX.md` and the topic first. Reuse what applies.
2. Research only a real gap: a claim that carries a decision and is unknown,
   conflicting, stale or outside what was studied.
3. Add the source card from `templates/source-card-template.md`.
4. Add or update the topic from `templates/topic-template.md`.
5. Update `INDEX.md`.
6. Cite claim IDs from the plan or rule. Keep findings apart from judgment.
