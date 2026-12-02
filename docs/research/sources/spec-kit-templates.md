# Source: GitHub Spec Kit templates and methodology

- **Kind:** first-party-product-statement
- **Author / publisher:** GitHub (open source repo)
- **Published:** n/a
- **Accessed:** 2026-12-02
- **Durable link:** https://github.com/github/spec-kit (raw files: templates/constitution-template.md, spec-template.md, plan-template.md, spec-driven.md)
- **Read:** directly (partial: README via fetch digest; four raw files read in full)
- **Supports claim IDs:** strategy-and-decision-records#strategy-doc-001, strategy-and-decision-records#strategy-doc-003, strategy-and-decision-records#strategy-doc-004, strategy-and-decision-records#strategy-doc-005

## Method
Downloaded the raw template files and grepped them.

## Population / sample
n/a (framework description)

## Findings
- Constitution template: a project name, five named core principles (each a title plus description), two free extra sections (examples: constraints, security, workflow, quality gates), a Governance section (amendment rules, compliance checks), and a footer with version, ratified date and last-amended date. Methodology doc says nine articles; three are left for each project to define.
- Spec template: header (branch, created, status, input); User Scenarios and Testing (mandatory; prioritised P1-P3 stories, edge cases); Requirements (mandatory; functional requirements, key entities if data); Success Criteria (mandatory; measurable outcomes); Assumptions (including out-of-scope items and dependencies).
- Plan template: Summary, Technical Context, Constitution Check, Project Structure, Complexity Tracking (deviations must be justified).
- Unknowns: the literal marker [NEEDS CLARIFICATION: specific question] is used for every ambiguity instead of guessing; the spec checklist requires none remain before planning. VERIFIED in the repo.

## Limitations
This is a feature-spec kit, not a business strategy template.

## Notes
Useful model for open questions: inline marker plus a gate that blocks the next stage.
