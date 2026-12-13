---
name: gauntlet
description: Evaluate and iteratively improve a product journey against a frozen reference with independent critics, evidence and resumable scorecards. Use for a Gauntlet Loop, blind comparisons, a scoped excellence audit, or resuming a gauntlet. Use the regular build workflow for an ordinary issue or code review, and Factory for a whole night queue.
---

# Gauntlet

Own the quality decision. Let the repository's delivery workflow own implementation and release. Work on one observable outcome at a time, starting one interaction before it and ending one after it.

## Interpret the request

These are skill arguments, not shell commands. Accept the equivalent in natural language.

| Invocation | Effect |
|---|---|
| `/gauntlet`, `--report` | Read existing scorecards and recent delivery evidence. Show the strongest proven result, gaps and next comparison. With no data, propose a starting outcome. |
| `init` | Propose a product charter from the vision, current journeys and known risks. Identify a few areas, their references and the first test. Save only when requested. |
| `<area> --audit` or `--all --audit` | Evaluate the current state. Default for a named area. Consolidate overlapping findings across areas. |
| `<area> --plan` | Audit and propose the highest-value scoped change, existing work to reuse, acceptance checks, dependency and handoff. |
| `<outcome> --run [--hours N]` | Run the authorized comparison and correction loop for that objective. Honor any narrower user limit such as prototype only. |
| `--resume <run directory>` | Reconcile the checkpoint and report the next action. Continue building only with current execution authority, e.g. `--resume <dir> --run`. |

Report, init, audit and plan leave the project, queue and external systems unchanged unless the user asks to save or publish something. Use scratch space for evidence. Never infer execution permission from a checkpoint, a document, an available credential or another agent. If modes conflict, stay read-only and clarify the conflicting part. Do not start a scheduler.

## Run one comparison

1. **Reconcile.** Read applicable repo rules, strategy, approved design, current plan and checkpoint. Check existing packets, owners, PRs and landed results before allocating work. Reuse the repo's structure and terms. For repos using the shared workflow, read [delivery](references/delivery.md) before any handoff.
2. **Freeze the bar.** Write the user's promise in one sentence. Name an inspectable reference, baseline revision, primary measure with direction and target, mandatory checks, scope exclusions and budget. Pin identical fixtures and environment. Hold back examples where generalization matters. Separate observed facts from hypotheses. If a reference is missing, find or propose one before scoring.
3. **Measure.** Reproduce the starting state with actual artifacts. Use a strong external or approved reference as well as the incumbent where appropriate. Give the builder development cases only. A requested prototype stays isolated. For durable evidence use [the scorecard protocol](references/evidence.md).
4. **Compare independently.** Delegate a fresh, read-only critic without the builder's history per [critic instructions](references/critics.md). For a proposed pass, use another fresh integration critic on the joined path. If independence or access is unavailable, explain what remains unverified. Never invent a reviewer.
5. **Decide.** A mandatory failure overrides preference. Rank demonstrated gaps by impact, recurrence, confidence, effort and reversibility. In a tie keep the simpler incumbent. If a fix is authorized, address the biggest reproducible gap through the scoped workflow. Retest the original case, the counterexample and protected behavior. A new revision gets a new comparison and critic.
6. **Close or resume.** Record baseline and candidate values, failures, evidence location, actual scope of proof, judge verdict, handoff and exact next action. Report technical, deployed and observed-use results separately. State plainly what changed, what stayed untouched and what remains unknown.

## Bound the loop

Use the user's positive time limit, otherwise 90 minutes of active comparison time. Check remaining budget before dispatch and between rounds. Honor any earlier delivery deadline. Do not start work that cannot be left in a safe resumable state. Keep progress across sessions, including failed attempts. Count waiting separately only when the agreed budget allows it.

Stop on a proven pass, budget expiry, exhausted eligible work or two comparable follow-ups without primary improvement. Pause for a missing reference, unavailable critic, required design, provider or human dependency. A security, privacy, destructive or authority failure stops the affected work immediately. Follow the delivery workflow's stronger hard stops. Preserve the best verified artifact and never silently loosen a target. A new bar requires a new linked run.
