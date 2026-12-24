# Keys

Read before you ask Zack for a key, token, password or project setting, and before you write a wizard stage or an ask that does. Each one is asked for at most once per project on a Mac, then reused.

## Look first

Stop at the first place that has it. Names only: never print a value.

1. **The project's saved keys:** `bash ~/Developer/dev-workflow/scripts/keys.sh find NAME` (or `list`). It works from any worktree and reads `.env.keys`, `.env` and `.env.local` in the main checkout.
2. **Vercel, for a project deployed there:** `vercel env ls` lists the names. A `Config` row can be read back; a `Secret` row cannot. For a readable one, `vercel env pull <scratch file> --environment=development` in a scratch folder, take the one value, and delete the file. Never pull over `.env.local`, and never pull production for a value development has.
3. **A connected tool that returns it:** the Supabase connector gives a project's URL and publishable keys.
4. **The same key under another name.** Read the code or workflow that uses it.

A public value (`NEXT_PUBLIC_*`, a publishable key, a project URL) is the agent's to find. It is not a secret and not Zack's step.

GitHub secrets, Vercel `Secret` rows and Supabase function secrets never show a value again. Finding a name there proves the key was set once, not that it can be reused. If the job only needs the key where it already is, use it there and ask for nothing.

## Ask once, and keep it

When every place comes up empty, hand Zack one command. It prompts silently, saves the key for the project, then sends it on:

`bash ~/Developer/dev-workflow/scripts/keys.sh -C ~/Developer/<repo> save NAME --starts-with <prefix> --gh-secret`

- Always `save`, even when the key is only wanted in GitHub, Vercel or Supabase. A key sent there and saved nowhere else is a key he gets asked for again.
- `--gh-env <environment>` and `--gh-var` are the other GitHub destinations. Leave them all off to save only.
- Say in one line which places were checked, what the key is for, and link the page it comes from.
- Need several? Ask for them all in one message.

## Reuse it

- Another GitHub destination: `keys.sh send NAME --gh-secret`.
- A command that needs it: `keys.sh run NAME -- <command>`. The key reaches that command and nothing else.
- Somewhere else, such as Vercel: `keys.sh run NAME -- sh -c 'printf %s "$NAME" | vercel env add NAME production'`.
- A key that is refused or expired: check that first, then ask with `save NAME --replace` and say why it has to change.

## Limits

- `.env.keys` is a plain file only his account can read, and git ignores it. `keys.sh` refuses to write it in a repo that would commit it. It is not `.env`, because frameworks load `.env` on their own and a production key there can point local work at production.
- It is per Mac. The other Mac has its own, so a key may be asked for once on each.
- Having a key saved is not permission to use it. A production change still needs its own yes.
