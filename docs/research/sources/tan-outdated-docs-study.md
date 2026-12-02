# Source: Detecting outdated code element references in repository documentation (Tan, Wagner, Treude)

- **Kind:** telemetry
- **Author / publisher:** Wen Siang Tan, Markus Wagner, Christoph Treude; Empirical Software Engineering (2024); arXiv 2212.01479
- **Published:** 2022-12
- **Accessed:** 2026-12-02
- **Durable link:** https://arxiv.org/abs/2212.01479
- **Read:** directly (partial): abstract page plus the PDF text extracted locally; results sections skimmed by keyword, not read end to end
- **Supports claim IDs:** strategy-and-decision-records#strategy-doc-006

## Method
Automated detection of code names in README and wiki text that no longer exist in the source, run over full commit history.

## Population / sample
More than 3,000 GitHub projects: the 1,000 most popular, plus Google-owned projects (1,907 had full-history analysis); 800 of the popular set had full history analysed.

## Findings
- 28.9% of popular projects currently contain at least one outdated reference; 82.3% (658/800) were outdated at some point in their history. Google projects: 29.7% outdated at some point.
- Outdated references were present on average about 4.7 years (popular) and 4.2 years (Google) before fix.
- Of references, 12.3% (popular) were outdated at some point; about 1.3% became outdated again after a fix.

## Limitations
Measures only broken code-name references in READMEs and wikis, not strategy or design documents. Heuristic detector; open source projects only.

## Notes
Real data, but about technical documentation drift. No study found on strategy-document readership or update frequency. A 2003 developer survey and a 2019 issue taxonomy (39% of documentation content problems relate to up-to-dateness) appeared only in search summaries and were not read.
