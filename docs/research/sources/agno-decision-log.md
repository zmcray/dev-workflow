# Source: Agno docs: Decision Log store (and related agent decision-log projects)

- **Kind:** first-party-product-statement
- **Author / publisher:** Agno (framework docs); other items are small open-source repos
- **Published:** n/a
- **Accessed:** 2026-12-02
- **Durable link:** https://docs.agno.com/learning/stores/decision-log
- **Read:** summary only (search results, pages not opened)
- **Supports claim IDs:** strategy-and-decision-records#strategy-doc-008

## Method
Framework documentation, as summarised by a search tool.

## Population / sample
n/a

## Findings
An agent framework stores decisions as rows on a Postgres-backed store with the decision, reasoning, type, context and timestamp, and lets the agent decide what is worth logging. Small libraries log options, choice, rationale and later observed outcome. A structured-decisions product for coding agents stores title, rationale, alternatives and an enforcement level. None of the results described a schema for assumptions or links from decisions to the assumptions they rest on.

## Limitations
Not read directly. These record an agent's own run decisions, not product strategy. No evidence on outcomes.

## Notes
Shows the table pattern exists and is cheap; gives no evidence that rows beat prose for strategy.
