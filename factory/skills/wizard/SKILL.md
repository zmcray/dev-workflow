---
name: wizard
description: Generate an interactive bash wizard that walks a human through steps only they can perform. Use when provisioning infrastructure, setting up credentials or CI secrets, walking an unfamiliar third-party dashboard, or a cutover that needs the person's hands. Don't invoke this for steps the agent can perform itself, for a short procedure the person already knows (five lines or fewer and nothing to capture: say the steps in chat or in the Pulse ask), or to collect a review or approval (that is a Pulse ask or a question in the session).
---

# Wizard

A **wizard** is a bash script that walks a human, step by step, through a manual procedure that's tedious to do by hand and tedious to re-explain to an AI every time. It opens each URL, says exactly what to click and copy, captures the values, writes them where they belong (`.env`, GitHub secrets), confirms at every stage, and shows how many stages are left. It might configure third-party services or move the project from one state to another. It never exists just to collect a review or approval: applying a migration Zack has approved is the agent's job, not a wizard's.

Whether a step goes to the person at all is the ask ladder's call (`~/Developer/dev-workflow/rules/asks.md`). A wizard is its last rung: it holds only the stages that survive the cut below.

The delightful UX is already solved by [template.sh](template.sh): stage-by-stage progress, confirmation gates, cross-platform URL opening (including WSL), hidden secret entry, idempotent `.env` upserts, `gh secret`/`gh variable` writes, and a closing summary. **Your job is only to scope the procedure and author its stages.** The library above the `STAGES` marker is identical in every wizard; that consistency is the point: never hand-edit it.

A wizard is ephemeral by default: built for one run, saved to a scratch or `scripts/` path, deleted when the job's done. Commit it only when the user wants a repeatable setup path that should live in the repo.

## Only the steps that need hands

A wizard holds only what needs the person's own hands: a click on a page no tool reaches, a sign-in, a value only a vendor dashboard shows. Everything an agent can do or check with a tool it has (a CLI or API, SQL, a connector such as Linear, Supabase or the routines API) is the agent's, before or after the wizard, never a stage:

- **No confirm-a-fact prompts.** Never ask the person whether an issue is Done, a PR merged, a setting is on or a row exists. The agent reads it. A precondition the agent finds unmet stops the handoff before the wizard runs.
- **No queries to paste.** Never hand the person SQL, a curl or a command to run and read back. The agent runs reads itself.
- **No record-what-you-chose prompts.** The agent reads the result from the system afterwards.
- **Settings an API can set, the agent sets** (a routine's schedule or connectors, a repo setting, an env var through a CLI), with the person's yes in chat, instead of walking them through the screen.
- **A setting on a page where Zack is already signed in is not a vendor screen** that earns a wizard (GitHub repo settings, Vercel, the routines page, Linear, a database dashboard). The agent sets it through the browser after his yes in chat names the exact setting, then reads it back (`~/Developer/dev-workflow/rules/asks.md` > A setting on a signed-in page). If the page asks him to sign in first, that sign-in is a line in the chat, not a wizard. What stays a stage: typing or reading a secret, a sign-in, a consent screen, a purchase, an agreement.
- **Each stage is the click and where it happens.** The last stage says to come back to chat, where the agent verifies everything and reports.

If nothing is left after the cut, there is no wizard: do the work in chat. If what is left is short, there is no wizard either (**Does it need a script?**, below). Example of the cut: a routine-setup wizard asked the person to confirm an issue was Done, paste SQL to check a stamp row, say which connectors were attached, and record which paste format they used. Every one of those was an agent read. What belonged in the wizard: create the routine on its page and paste the launcher.

## Does it need a script?

"Needs hands" is not enough. A wizard is for a procedure that is long or unfamiliar: a secret to type silently, several vendor screens to walk, or a value to capture and write somewhere. Ask this before writing one, and again after every cut:

- **Rough test.** Hands steps that fit in five lines or fewer, with nothing to capture, get no wizard. Say them in the chat message, or put them in the steps of the Pulse ask when nobody is in the session.
- **No polling, waiting or verifying.** A wizard never loops until a device, a deploy or a check shows ready, and never verifies what an agent can read. The person says they are done in chat and the agent reads the state. The one check that stays in a wizard is on a secret the person just typed, which no agent may see.
- **Skip what is already set.** Before handing anything over, the agent reads what it can (a device's state, a setting, a secret's name) and leaves out every step that is already done.
- **A trim can empty a wizard.** When a wizard is cut down to its hands-only steps, apply this test again. If it fails, delete the wizard and move its steps to chat or the ask.

Example of a wizard that should not exist: one written overnight to get an iPhone ready for a CI step. After the hands-only cut it was still 273 lines, and all it did was say "plug in the phone, unlock it, tap Trust", wait for Enter, then poll `xcrun devicectl` until the phone showed as connected. The steps fit in one sentence, the person knew them, one of them was already done, and the poll was a read the agent ran from chat the next day. It should have been one chat message and one agent check.

## Process

### 1. Scope the procedure

Work out every manual step the human must take and every value that gets captured along the way. Read the repo first, don't ask cold:

- For setup: `.env`, `.env.example`, `.env.*`, `README`, `docker-compose*`, framework config, and `.github/workflows/*` (every `secrets.*` / `vars.*` reference is a value the wizard must produce). First look for each one per `~/Developer/dev-workflow/rules/keys.md`: a key already saved gets no stage. A key the wizard does capture is saved with `~/Developer/dev-workflow/scripts/keys.sh save`, not only sent to a vendor, so it is never asked for again.
- For a migration or transition: the current state, the target state, and the irreversible actions between them.

Then cut every step an agent can do or check (**Only the steps that need hands**, above) and move it to the agent's own pre-check or verify list. Apply **Does it need a script?** to what is left: below the bar, stop here and give the steps in chat or in the ask. Show the user the ordered list of what is left and the values each produces, and confirm: they may add, drop, or reorder.

**Done when:** every stage is named in order, and for each captured value you know (a) where the human gets it, (b) where it's written (`.env`, a GitHub secret, both, or nowhere; some stages are pure actions), and (c) whether it's secret (hidden entry) or public.

### 2. Map each stage's journey

For each stage, write the precise path a human follows: which URL to open, what to do there, where a value is shown, which variable it fills: e.g. "Dashboard → Developers → API keys → Reveal test key → copy". Where you don't actually know the current UI or the exact command, say so and ask the user or check the docs: never invent steps that may not exist.

**Done when:** every stage traces to concrete instructions a stranger could follow.

### 3. Author the wizard

Copy `template.sh` to the target path. Replace the example stage with one `stage` per step, in dependency order. Use the library helpers: `stage`, `say`/`step`, `open_url`, `ask`/`ask_secret`, `write_env`, `set_secret`/`set_var`, `pause`/`confirm`. Set `TOTAL_STAGES` to the number of stages you wrote.

Hold the bar the template sets: open the URL before asking for its value, use `ask_secret` for anything secret, `write_env` every persisted value, `set_secret` only the values CI actually needs, and `confirm` before any irreversible action. Each `stage` clears the screen so only the current step is visible: keep a stage to one focused task so nothing the human needs scrolls away. Don't touch the library above the marker.

### 4. Verify and hand off

- `bash -n <script>`; run `shellcheck` if available; run the lint, `node <skill folder>/lint.mjs <script>` ([lint.mjs](lint.mjs), in this skill's folder; it needs `node`).
- The lint fails a stage that has the person paste a query and read back the result, confirm a fact an agent can read, or run another wizard, and names the stage. Cut that stage to the agent's pre-check or verify list, then apply **Does it need a script?** again. It is a heuristic on the stage text: a stage it passes can still be agent work, so the cut above still applies.
- `chmod +x <script>`.
- Don't run it end-to-end yourself: it opens browsers and blocks on human input. Trace it statically instead: every value from step 1 is captured and lands where step 1 said, and every `set_secret` name exactly matches a `secrets.*` reference in CI.
- Tell the user how to run it, only once it is on their machine (**Hand over only what is on their machine**, below). If it's a repeatable setup path, commit it and link it from the README so the next person runs the script instead of asking an AI.
- Write down the agent's verify list (each check and the tool that runs it) where the next agent finds it: the issue comment for a committed wizard, the chat otherwise. When the person comes back, run every check yourself and report pass or fail. Never ask them to check.

## Hand over only what is on their machine

The person runs a wizard from the repo's main checkout: its own folder under `~/Developer/`, never a worktree under `.claude/worktrees/` or a scratch path. That folder is often behind GitHub or on an old branch, so a relative `bash scripts/wizards/<file>.sh` fails with "No such file" even after the wizard merged. That was every missing-file case in the 2026-10-17 to 2026-12-01 audit. A wizard run from a worktree also writes its `.env` there, not where the app reads it. So before any hand-off (a chat message, a Pulse ask, a `Wizard:` line on an issue):

- **On the default branch.** A committed wizard's PR is merged first (merge on green). Never hand over a wizard that lives only on a branch or in a worktree.
- **Then check the main checkout.** Run `git -C <main checkout> fetch`. If it is on the default branch with a clean tree, fast-forward it (`git -C <main checkout> pull --ff-only`) and check the exact file with `test -f <main checkout>/scripts/wizards/<file>.sh`, in the same turn as the hand-off.
- **The full command.** In chat, hand over the absolute form that starts at the repo root: `cd ~/Developer/<repo> && bash scripts/wizards/<file>.sh`.
- **When the folder cannot move, run it from the default branch.** The main checkout is on another branch, has uncommitted work, or another worktree holds the default branch: leave the folder alone, check the file with `git -C <main checkout> cat-file -e origin/<default>:scripts/wizards/<file>.sh`, and hand over `cd ~/Developer/<repo> && bash <(git show origin/<default>:scripts/wizards/<file>.sh)`. It still runs from the repo root, so `.env` lands in the right place.
- **A Pulse ask** keeps its fixed `wizard` field (`bash scripts/wizards/<file>.sh`), and its prompt gives the full command above.

A one-run wizard that is never committed follows the same rule: save it at an absolute path outside any worktree, check it with `test -f`, and hand over `cd <repo root> && bash <absolute path>`.
