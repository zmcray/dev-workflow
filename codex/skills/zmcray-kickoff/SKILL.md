---
name: zmcray-kickoff
description: Wire a repo into the McRay build system from Codex. Use when the user invokes /zmcray:kickoff, $zmcray-kickoff, asks to set up a repo for the workflow, or needs git/GitHub/Linear/AGENTS.md/PROJECT.md/docs/plans scaffolding before Caspian or build.
---

# ZMcRay Kickoff

Run the one-time repo setup workflow. Treat `/zmcray:kickoff` as an alias for this skill.

Kickoff creates the project shell. It does not create product issues; `$caspian` creates PRDs and labeled issues.

## 1. Location and Git

Confirm the working directory is under `~/Developer`. If it is under iCloud, `~/Documents`, `~/Library/Mobile Documents`, or another synced Work folder, stop and tell the user to move it to `~/Developer/[kebab-name]`.

Run `git rev-parse --is-inside-work-tree`. If not a repo, initialize git, set branch `main`, and ensure `.gitignore` covers at least:

```gitignore
node_modules/
.next/
dist/
build/
.env
.env.*
.DS_Store
```

If it is already a repo, note the current branch and continue.

## 2. GitHub Remote

Run `git remote get-url origin`.

- If present, print it and confirm it is intended.
- If missing, offer to create a private repo named after the folder using `gh repo create [folder-name] --private --source=. --remote=origin --push`. Confirm name and visibility before creating.
- If `gh` is missing or unauthenticated, print the manual remote commands instead of failing.

## 3. Directories

Ensure:

```text
docs/plans/archive/
docs/checkpoints/
```

Plans live in `docs/plans/`; completed plans move to `docs/plans/archive/`.

## 4. Linear Project

Use `.linear-project.json` at repo root as the durable link:

```json
{ "id": "...", "slug": "...", "name": "...", "team": "MCR" }
```

If the file exists with `id`, confirm and continue. Otherwise use Linear tools to find a unique Mcraygroup project by normalized repo name or `Local Path: ~/Developer/[name]`.

If no unique match, ask:

```text
1. Create a new Linear project for this repo
2. Link to an existing Linear project
3. Skip Linear linkage
```

Create/link only after the user chooses. When linked, write `.linear-project.json` and ensure the Linear project description carries the local path.

## 5. AGENTS.md Layer

Ensure the repo has the canonical workflow block. Prefer running the idempotent deploy script if present:

```bash
bash ~/Developer/dev-workflow/deploy-agents-md.sh
```

If unavailable, update `AGENTS.md` manually from `~/Developer/dev-workflow/AGENTS.workflow.md`. Ensure `CLAUDE.md` imports `@AGENTS.md`.

## 5B. One saved home for keys

Every project starts with one saved home for its keys, so each key is asked for once and reused (`~/Developer/dev-workflow/rules/keys.md`).

1. Run `git check-ignore -q .env.keys`. If it fails, add `.env.*` to `.gitignore` (and `!.env.example` if that file is tracked), then check again. Do this for a repo that already existed too: `keys.sh` refuses to save in one that would commit the file.
2. Make sure `AGENTS.md` has a `## Where keys live` section above the canonical block. Copy it from `~/Developer/dev-workflow/templates/AGENTS.md.template` if it is missing.
3. Fill it with the names, never values, of keys that already exist: `bash ~/Developer/dev-workflow/scripts/keys.sh list`, `gh secret list`, `gh variable list`, and `vercel env ls` when the repo is on Vercel. Put each one under the line that says whether it can be read back.
4. Ask for no key now. When a later step or build needs one, follow `rules/keys.md`: look first, then hand over `keys.sh save` once.

## 6. Database migration auto-deploy (if the repo uses Supabase)

Detect Supabase: a `supabase/` directory (or `supabase/config.toml`), or `@supabase/supabase-js` in `package.json`. If none, skip this section.

A Supabase repo MUST have an automatic path that applies migrations to the **production** database before it ships — deploying code never applies migrations (they are a separate ship), so without this the app runs ahead of its schema and every page reading a not-yet-applied column/table 500s in prod. Confirm one is in place, and set it up if not:

- **Default (no stored secrets):** Supabase dashboard → project → Integrations → GitHub → connect this repo. Set **Working directory** to the folder that *contains* `supabase/` (repo root `.`, or a subdir like `app`/`atlas` if nested — a wrong path silently applies nothing); **Deploy to production** ON → branch `main`; **Automatic branching** OFF (per-PR preview databases are billable and bypass the spend cap). This is an OAuth click-through — prompt the user through these settings and confirm.
- **Fallback:** a `supabase db push` GitHub Action on push to `main` (path-filtered to the migrations dir) with `SUPABASE_ACCESS_TOKEN` / `SUPABASE_PROJECT_ID` / `SUPABASE_DB_PASSWORD` repo secrets (look first per `rules/keys.md`, then `keys.sh save NAME --gh-secret`, which keeps each one for reuse; never by scraping the keychain).

Don't consider a Supabase repo fully wired until this exists.

## 6B. Vercel previews build only for screen changes (if the repo deploys on Vercel)

Detect Vercel: a `vercel.json` or `vercel.ts`, a `.vercel/project.json`, or a Vercel project linked to this GitHub repo. If none, skip this step, and run it the day the repo is first linked to Vercel.

A Vercel-linked repo ships the screens-only ignore step from day one, so a preview builds only when a pull request changes a web screen:

1. Copy `~/Developer/dev-workflow/templates/vercel-ignore.sh` to `scripts/vercel-ignore.sh` inside the Vercel project's Root Directory (`chmod +x`).
2. Edit only its settings block. Set `DEFAULT_BRANCH`. List in `SCREEN_PATHS` the files behind the web screens (pages, routes, components, styles, public assets and the frontend build config they rely on), as patterns relative to the repo root, even when the Root Directory is a subfolder. Keep API routes, server code, the database, tests, scripts and docs out. A repo with no web screens leaves `SCREEN_PATHS` empty: no preview builds.
3. Set `"ignoreCommand": "bash scripts/vercel-ignore.sh"` in that folder's `vercel.json` (or `ignoreCommand` in `vercel.ts`). It overrides the dashboard's Ignored Build Step. If the dashboard already has one, keep its production behavior in the script's `production()` and tell the user the dashboard field can be cleared.
4. Production and the default branch always build. Never add a production skip here.
5. Check it: replay a few recent PRs through the script with Vercel's variables set (`VERCEL_ENV=preview`, `VERCEL_GIT_COMMIT_REF`, `VERCEL_GIT_COMMIT_SHA`) and confirm screen PRs build and the rest skip. The first PR's build log shows a `vercel-ignore:` line saying why.

A branch's first preview always builds, because Vercel's clone has no remote and the script cannot see where the branch started. A skipped build still bills one minute (4 CPU-minutes). So the saving is small; the point is a preview for every PR that changes a screen, which the factory's Morning check uses.

## 7. GitHub Actions cost and safety audit

If `.github/workflows/` is absent or empty, record "no workflows" and continue; do not create general-purpose CI by default. Otherwise inspect every workflow against the canonical **CI cost discipline** in `~/Developer/dev-workflow/rules/ci.md`:

1. Record repository visibility and runner class.
2. Apply safe defaults where missing: workflow/ref concurrency with cancellation, short artifact retention, failure-only diagnostics, and secret/config preflights for scheduled or external-service jobs.
3. Check that docs-only or monorepo path skipping goes through the **change-classification gate** in `~/Developer/dev-workflow/rules/ci.md`: one always-running required gate, no workflow-level `paths:` filters on required checks, unknown paths run full CI. Verify the branch-protection required checks before changing triggers or check names.
4. Flag expensive runner tiers, duplicated matrices, tiny fragmented jobs, large artifacts, and full suites on every push. Prefer a fast required PR gate plus full merge/manual coverage without weakening required coverage.
5. Keep scheduled workflows disabled until required secrets and configuration are confirmed.
6. Check the **CI tiers** rule in `~/Developer/dev-workflow/rules/ci.md`: a path-mapped PR gate under ~10 minutes, one build reused by every test step, full suites and release/archive/deploy jobs on the default branch only, and flaky tests quarantined. If the repo breaks any of these and the fix is not a safe mechanical edit, file one `Platform: hardening` issue to bring CI in line (priority Medium, `flow:standard`, `ops`) and say so in the handoff.

Apply unambiguous repository-local fixes and surface topology or branch-protection choices in the handoff.

## 8. PROJECT.md

If `PROJECT.md` is missing, create the slim file:

```markdown
# [Project Name]

## Identity

| Field | Value |
|-------|-------|
| Linear | [project name or "none"] |
| GitHub | [remote URL or "none"] |

## Current Status

[Updated each build session by zmcray-wrap]

## Build Log

| Date | What happened |
|------|---------------|
| [YYYY-MM-DD] | Repo wired into build system. Linear: [project or "none"]. GitHub: [repo or "none"]. |
```

If a richer legacy file exists, preserve it and add missing Linear/GitHub identity rows.

## 9. Commit and Handoff

If setup files changed, stage and commit with:

`chore: wire repo into build system`

Push only when a remote exists and the user has approved remote creation/push. Close with the correct next step:

- No PRD/issues yet: suggest `$caspian`.
- Active issues exist: suggest `$zmcray-build`.
- One-off build: suggest `$zmcray-build [task]`.
- Linear skipped: suggest free-text `$zmcray-build [task]`.

## Success Criteria

Repo is under `~/Developer`, git exists on `main`, GitHub remote exists or manual path is printed, docs directories exist, Linear link is written or explicitly skipped, `AGENTS.md` and `CLAUDE.md` are wired, `.env.keys` is ignored by git and `AGENTS.md` lists existing keys by name under `## Where keys live`, any Supabase repo has an automatic migration-to-prod path configured, any Vercel-linked repo builds previews only for screen changes (`scripts/vercel-ignore.sh` wired as `ignoreCommand`), `PROJECT.md` exists, and setup changes are committed when appropriate.
