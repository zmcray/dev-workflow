# Source: Notion API request limits

- **Kind:** first-party-product-statement
- **Author / publisher:** Notion
- **Published:** n/a
- **Accessed:** 2026-12-02
- **Durable link:** https://developers.notion.com/reference/request-limits
- **Read:** directly (full page, via summarizer)
- **Supports claim IDs:** strategy-and-decision-records#strategy-doc-008

## Method
Vendor reference.

## Population / sample
n/a

## Findings
Per connection: 600 requests per minute on Business and Enterprise, 180 on other plans, with a separate roughly 3 per second cap on database queries and a shared workspace budget. A write that returns 503 may have saved, so read before retrying. Per-request caps: 1,000 blocks and 500 KB, 2,000 characters per rich-text run, 100 relations or options.

## Limitations
Vendor claim. MCP has its own limits page not read.

## Notes
A large strategy page has to be written in chunks.
