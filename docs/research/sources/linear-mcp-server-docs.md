# Source: Linear MCP server documentation

- **Kind:** first-party-product-statement
- **Author / publisher:** Linear
- **Published:** n/a
- **Accessed:** 2026-12-02
- **Durable link:** https://linear.app/docs/mcp
- **Read:** directly (full page, via summarizer)
- **Supports claim IDs:** strategy-and-decision-records#strategy-doc-008

## Method
Vendor documentation.

## Population / sample
n/a

## Findings
Hosted server at one streamable-HTTP endpoint, with a read-only variant endpoint and a deprecated SSE one. Sign-in is OAuth with dynamic client registration, or a bearer token or API key in the header. Read-only can be had by scope, endpoint or a read-only key. The page says the server can read and change issues, projects and documents, and does not mention initiatives. It names no tools. Team scoping exists but does not cover workspace data. OAuth connections need reconnecting after a 25-day refresh window.

## Limitations
Vendor claim. Page lists no tool names.

## Notes
Doc size and markdown fidelity limits are not on this page.
