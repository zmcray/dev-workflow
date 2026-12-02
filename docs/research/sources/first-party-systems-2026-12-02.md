# Source: First-party check of the owner's own systems (2026-12-02)

- **Kind:** qualitative
- **Author / publisher:** the session that shaped the strategy standard
- **Published:** n/a
- **Accessed:** 2026-12-02
- **Durable link:** n/a (repositories, the issue tracker and the shared database, read on the access date)
- **Read:** directly (read-only queries and file listings)
- **Supports claim IDs:** strategy-and-decision-records#strategy-doc-010

## Method

A read-only pass over the owner's product repositories, the issue tracker, the
frozen wiki workspace and the shared database, on one day. Counts are of files
and rows as they stood. Nothing was changed.

## Population / sample

One solo founder's portfolio: about 16 small software products built mostly by
coding agents, plus a few non-software ventures.

## Findings

- No product repository had a strategy file or a decisions file. Twelve had
  requirements documents. Architecture decision records existed in three.
- The requirements template already carries a product type (internal, external
  or hybrid) and asks each document to cite a strategy "track". With no
  strategy file to read, the documents record that there is none.
- Every requirements document keeps its own decision log (20 rows in the most
  recent one) and a shelf of deferred work with a reopening date. Nothing
  gathers these across one product's documents.
- The shared database holds a decision log with 51 rows, all at firm or
  operating-system level and none for a product. A row starts as a draft, is
  settled only on the owner's approval of the exact wording, and is then never
  edited: a change of mind is a new row that supersedes the old one. Each row
  carries a reversibility note and a trigger for revisiting it. The write
  function already takes a product name.
- A standing rule says product decisions stay in a decisions file in each
  repository. No repository had that file.
- The issue tracker held 18 initiatives with one-line summaries and 43
  documents, nearly all copies of requirements documents attached to a
  project. Its documents have no fields for a decision's state.
- One non-software venture keeps a living list of decision forks in a file,
  each marked open, leaning, parked or locked, grouped into three decision days
  about ten weeks before the access date. Of 17 dated forks, 12 were still
  open, 4 leaning and 1 locked. The one lock was made when the owner answered a
  question put to him in a small interactive form.
- Another venture keeps one record per open question with a status flow (open,
  researching, drafting, answered) and fixed parts: the question, why it
  matters, a working answer, a research log and what would change the owner's
  mind.
- The wiki workspace has been frozen as read-only since the owner moved his
  contacts, roadmap and project registry out of it over the previous months.
- The owner's meeting recorder exposes transcript search to agents through its
  own connector; a search on the access date returned passages from meetings
  eleven weeks old.
- The weekly plan is drafted every Friday by a scheduled routine and approved
  by the owner. A standing rule keeps the morning deep-work block for work tied
  to an objective or key result.

## Limitations

One person's systems on one day. The fork-list finding is a single case with no
comparison: it shows that a dated list in a file did not get decided, not why.
Most fork rows had not been touched for ten weeks, so some may be decided in
the owner's head and not recorded.

## Notes

Product and venture names are left out because this repository is public.
