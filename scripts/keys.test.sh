#!/usr/bin/env bash
# Tests for keys.sh: a key is asked for once, found from every worktree, and never printed.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
K="$ROOT/scripts/keys.sh"
FAILS=0
ok() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }
is() { if [[ "$2" == "$3" ]]; then ok "$1"; else fail "$1 (got: $2)"; fi; }
has() { if grep -Eq -- "$3" <<<"$2"; then ok "$1"; else fail "$1"; fi; }
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$T/app" "$T/bin"; cd "$T/app"
git init -q; git config user.email t@example.com; git config user.name t
echo '.env*' >.gitignore; git add .gitignore; git commit -qm x; git worktree add -q "$T/wt" -b wt
cat >"$T/bin/gh" <<'G'
#!/usr/bin/env bash
[[ -f "$GH_FAIL" ]] && exit 1
printf '%s <%s> in %s\n' "$*" "$(cat)" "$PWD" >>"$GH_LOG"
G
chmod +x "$T/bin/gh"; export PATH="$T/bin:$PATH" GH_LOG="$T/gh.log" GH_FAIL="$T/gh.fail"
ALL=''
run() { OUT=$("$@" 2>&1 </dev/stdin); RC=$?; ALL+="$OUT"; }

run bash "$K" -C "$T/wt" find API_KEY <<<''; is "a key that is not saved exits 1" "$RC" 1
run bash "$K" -C "$T/wt" save API_KEY --starts-with sk_ --gh-secret <<<'  sk_s3cret=$x"#1  '
is "save from a worktree works" "$RC" 0
is "it lands in the main checkout, trimmed and whole" "$(cat "$T/app/.env.keys")" 'API_KEY=sk_s3cret=$x"#1'
is "the worktree gets no copy" "$([[ -e "$T/wt/.env.keys" ]] && echo yes || echo no)" no
is "only the owner can read it" "$(ls -l "$T/app/.env.keys" | cut -c1-10)" '-rw-------'
is "it is sent through stdin, not as an argument" "$(cat "$GH_LOG")" "secret set API_KEY <sk_s3cret=\$x\"#1> in $T/app"
run bash "$K" -C "$T/app" find API_KEY <<<''; is "it is found from the main checkout" "$RC" 0

: >"$GH_LOG"
run bash "$K" -C "$T/wt" save API_KEY --gh-var <<<'sk_other'
has "a saved key is not asked for again" "$OUT" 'already saved'
is "the saved one is reused" "$(cat "$GH_LOG")" "variable set API_KEY <sk_s3cret=\$x\"#1> in $T/app"
run bash "$K" -C "$T/wt" send API_KEY --gh-env Production <<<''
has "send needs no prompt" "$(tail -1 "$GH_LOG")" 'secret set API_KEY --env Production <sk_s3cret'
run bash "$K" -C "$T/wt" run API_KEY -- bash -c '[[ "$API_KEY" == "sk_s3cret=\$x\"#1" ]]' <<<''; is "run gives the command the key" "$RC" 0

run bash "$K" -C "$T/app" save OTHER_KEY --starts-with sb_ <<<'sk_s3cret_wrong'; is "the wrong kind of key is refused" "$RC" 2
run bash "$K" -C "$T/app" save OTHER_KEY <<<''; is "an empty paste is refused" "$RC" 2
run bash "$K" -C "$T/app" find OTHER_KEY <<<''; is "a refused key is not saved" "$RC" 1
run bash "$K" -C "$T/app" save OTHER_KEY sk_s3cret_arg <<<''; is "a value on the command line is refused" "$RC" 2

touch "$GH_FAIL"
run bash "$K" -C "$T/app" save OTHER_KEY --gh-secret <<<'sk_s3cret_two'; is "a failed send says so" "$RC" 3
run bash "$K" -C "$T/app" find OTHER_KEY <<<''; is "but the key is kept" "$RC" 0
rm "$GH_FAIL"
run bash "$K" -C "$T/app" save API_KEY --replace <<<'sk_s3cret_new'; is "a rotation replaces one line" "$(sort "$T/app/.env.keys" | tr '\n' ' ')" 'API_KEY=sk_s3cret_new OTHER_KEY=sk_s3cret_two '

printf 'export OLD_KEY="sk_s3cret old"\nBLANK_KEY=\n' >"$T/app/.env"
run bash "$K" -C "$T/wt" run OLD_KEY -- bash -c '[[ "$OLD_KEY" == "sk_s3cret old" ]]' <<<''; is "a key already in .env is reused" "$RC" 0
run bash "$K" -C "$T/wt" find BLANK_KEY <<<''; is "an empty line does not count as saved" "$RC" 1
run bash "$K" -C "$T/wt" list <<<''; has "list shows names" "$OUT" '^OLD_KEY  \(\.env\)$'

echo >"$T/app/.gitignore"
run bash "$K" -C "$T/app" save NEW_KEY <<<'sk_s3cret_three'; is "a repo that would commit the file is refused" "$RC" 2
if grep -q s3cret <<<"$ALL"; then fail "no value is ever printed"; else ok "no value is ever printed"; fi

core=$(cat "$ROOT/AGENTS.workflow.md"); rules=$(cat "$ROOT/rules/keys.md")
has "the core block looks before it asks" "$core" 'Never ask Zack for a key before looking for it: .*keys\.sh find'
has "the core block still bans printing a value" "$core" 'never print.* a secret value'
has "asks.md points at the key rule" "$(cat "$ROOT/rules/asks.md")" 'keys\.md'
has "the wizard skill saves through keys.sh" "$(cat "$ROOT/factory/skills/wizard/SKILL.md")" 'keys\.sh'
has "keys.md names Vercel's readable settings" "$rules" 'vercel env'
is "the new core line is within 300 characters" "$(grep 'keys\.sh find' "$ROOT/AGENTS.workflow.md" | awk 'length > 300' | wc -l | tr -d ' ')" 0

for f in commands/zmcray-kickoff.md codex/skills/zmcray-kickoff/SKILL.md; do
  k=$(cat "$ROOT/$f")
  has "$f checks that the key file is ignored" "$k" 'git check-ignore -q \.env\.keys'
  has "$f starts the key list" "$k" '## Where keys live'
  has "$f saves the Supabase secrets for reuse" "$k" 'keys\.sh save NAME --gh-secret'
done
is "a new project's AGENTS.md has one key list, above the core block" \
  "$(grep -nE '^## Where keys live$|^\{\{CANONICAL_WORKFLOW\}\}$' "$ROOT/templates/AGENTS.md.template" | cut -d: -f2 | tr '\n' ' ')" \
  '## Where keys live {{CANONICAL_WORKFLOW}} '

((FAILS == 0)) || { echo "$FAILS failed"; exit 1; }
echo "all passed"
