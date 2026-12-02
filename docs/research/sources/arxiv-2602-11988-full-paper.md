# Source: Evaluating AGENTS.md: are repository context files helpful for coding agents (full paper)

- **Kind:** experiment
- **Author / publisher:** Gloaguen, Mundler-Sasahara, Muller, Raychev, Vechev (ETH Zurich, LogicStar.ai); arXiv v3
- **Published:** 2026-02-12 (v1)
- **Accessed:** 2026-12-02
- **Durable link:** https://arxiv.org/html/2602.11988
- **Read:** directly (partial: first 100,000 of 103,165 characters of the HTML)
- **Supports claim IDs:** strategy-and-decision-records#strategy-doc-007

## Method
Three context-file conditions (none, AI-generated with each agent's own init command, developer-committed) run on two benchmarks: SWE-bench Lite (300 tasks, 11 Python repos with no committed context files) and a new set, CTXbench (138 tasks, 12 less-known Python repos that do have developer-committed files). Four agent/model pairs from several vendors, including one open-weight model served locally. One sample per task. Metrics: resolution rate, steps, cost, reasoning tokens, plus tool-call traces labelled by an AI judge.

## Population / sample
438 task instances, Python only, 23 repositories.

## Findings
- AI-generated files: about -0.5% success on SWE-bench and about -2% on CTXbench; neither significant. Developer-written files: about +2.4% on CTXbench, not significant. Developer files beat AI-generated files on CTXbench (p=0.038).
- Cost and steps rose reliably: AI-generated files added roughly 20-23% cost and 2.5-4 steps; developer files added up to about 19% cost.
- Agents obey the files (a tool named in the file is used far more), and run more tests and exploration, but repository overviews did not help the agent find the right files sooner.
- File length showed no clear link to success. Removing the testing section cut cost significantly.
- When all other documentation was stripped from the repo, AI-generated files helped by about 2.7%, suggesting benefits seen anecdotally come from under-documented repos.
- Authors' advice: omit AI-generated files for now; write by hand only non-standard conventions and requirements not already in the README; evaluate before adopting.

## Limitations
Python only, one sample per task, wide confidence intervals, small second benchmark, task = bug fix or feature on code. It does not test product strategy context or planning. Last ~3,000 characters unread (likely appendix tail).

## Notes
Bears on the question: files in the repo help most when they hold things the agent cannot infer (conventions, decisions). A long living strategy document is not what this tested, and it suggests loading it by default would add cost without lifting coding success.
