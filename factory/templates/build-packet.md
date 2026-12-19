# Build Packet (canonical template)

Lives in the Linear issue body. An issue without a complete packet never gets `spec-ready` and never enters the night queue. Copy this block:

```
## Build packet
Spec: [link to plan/PRD section, or inline]
Acceptance criteria:            # EARS-style; each maps to a test the agent can run, or says `not eyeballed`
- WHEN [trigger], the system SHALL [behavior]   (verified by: [test name, or `not eyeballed`])
Artboard: [link to approved design canvas, or "n/a (no UI)"]
File scope: [paths this issue may touch]        # migration in repo with production release manifest: include actual manifest + both schema-marker tests; existing LEARNINGS.md append-only; overlaps need an edge
Out of scope: [what this issue deliberately does not do]
Human gate: [none | procedure: … | judgment: … — exactly what a person must do]
Human step: [none | before build | before merge | after merge]   # when that step falls; only `before build` keeps the chunk off the night queue
```

Rules:

- **Grill before you write it.** A packet is produced by a `grilling` session (`skills/grilling`), run with `domain-modeling` so terms land in `CONCEPTS.md`. The session ends only when the frontier is empty: nothing left silently assumed. A packet written without one is a draft, not a contract. **One exception:** the night spec check (`/factory` Step 1c) writes packets for small `flow:ship` issues with no session, `Spec: night spec check <run_id>`. It may, because anything that would need a question is skipped with `sort:needs-answers` instead of specced, and the issue is small and reversible by its label.
- **Durable over precise.** The packet may sit in the queue for days. Describe interfaces, types, and behaviour, never file paths or line numbers (they rot); File scope is the one exception, and it names directories or globs, not lines. Say *what* the system should do, not *how* to edit the code.
- **Use the glossary.** Packet language is `CONCEPTS.md` vocabulary. A term that is not in the glossary yet gets added during grilling, not invented in the packet.

- **Every acceptance criterion is executable where it can be**: it names the test that proves it. A criterion only an eye can judge (how a screen looks) says `not eyeballed`: it ships, the agent's Morning check opens and compares the screen after merge (`/factory` > Morning check), a plain defect becomes a Bug, and only a taste difference or an uncheckable screen reaches Zack, in one ask per run. It never gates the chunk.
- **Artboard is required for any UI work.** The approved canvas is implementation input; night agents diff their screenshots against it. `n/a (no UI)` means the issue carries `design:none`, whatever its parent's rung.
- **File scope is a fence, not a hint.** For migrations in repos with a production release manifest, include the actual manifest and both schema-marker tests before overlap checks; count them toward the chunk bar and serialize any overlap. Outside the named paths, only append-only entries to the repo's existing `LEARNINGS.md` are allowed; no rewrites, deletions or new learnings file. Any other expansion = kick back with a Linear comment.
- **Human gate is mandatory.** `none` means the chunk can finish overnight with nobody present. Anything else (a product-direction call only Zack can make: picking between designs, a taste or naming call, a scope decision; credentials / 2FA / App Store / vendor console; a physical device the build cannot proceed without; an outside party) gets named here and the issue carries `gate:human`. Start the line with `procedure:` (a step that needs the person's hands; the label is a forecast that writes nothing, and it gets a wizard script only when it is long or unfamiliar enough to need one, written at the close of the night that reaches the step, `rules/chunks.md` > Wizards for human procedures), `judgment:` (a decision only Zack can make) or `approval:` (Zack's yes on built, checked work, such as a prod migration no standing approval covers). A judgment or an approval becomes a `human_step` ask, never a wizard; on an approval's yes the agent applies, checks and merges. Checking how a screen looks or behaves is not a gate: the canvas settles the design before build, and Zack catches the rest in daily use (MCR-2748). If the human step can be its own small chunk, split it so the rest stays hands-off.
- **Human step says when, and most steps come after the build.** `before build`: the code cannot be written until Zack decides, hands over a secret or signs in; the chunk stays off the night queue. `before merge`: the night builds it to a green PR and parks it there as a draft (a prod apply no standing approval covers, a key CI needs, a call on the built thing). `after merge`: the night merges it on green and leaves only the step (a sign-in, a dashboard setting, a phone check, an App Store submit). For both of those the night files the `human_step` ask the moment the build lands, and Pulse shows it the next morning (`/factory` > Step 4 > Human step after the build). Write `before build` only when the code truly cannot come first, or when there is no code at all (`Lands in: no PR`): then the step is the chunk. `Human gate: none` takes `Human step: none`.
- **Out of scope is mandatory**, even when it feels obvious. It is what keeps an unattended agent from helpfully doing more.
- **Keep it a chunk.** Well under an hour of agent time, about 5 files and 300 changed lines or fewer, 1-4 acceptance checks. Bigger than that, split it. File scope that overlaps another queued chunk needs a `blocked by` edge; disjoint scope with no edge means the two may be built at the same time.
- Complexity (`tier:*`), routing (`lane:*`), and merge trust (`class:*`) are labels, never packet fields. The packet never names a model; `DISPATCH.md` maps tier to model at dispatch time. Dispatch decisions stay out of the spec.
