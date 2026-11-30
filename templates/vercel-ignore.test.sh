#!/bin/bash
#
# Tests for templates/vercel-ignore.sh, the screens-only Vercel ignoreCommand.
# Builds throwaway git repos and runs the script the way Vercel does: from the
# project folder, with Vercel's variables set. Exit 1 means "build", 0 "skip".
# Runs on macOS /bin/bash 3.2 and on CI's bash: no associative arrays, no mapfile.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/templates/vercel-ignore.sh"
FAILS=0

ok() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/vercel-ignore-test.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
G() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main -c commit.gpgsign=false "$@"; }

# commit REPO FILE: write FILE and commit it; prints the new SHA
commit() {
  mkdir -p "$1/$(dirname "$2")"
  echo "$RANDOM $2" >>"$1/$2"
  G -C "$1" add -A >/dev/null && G -C "$1" commit -qm "change $2" && G -C "$1" rev-parse HEAD
}

# The "GitHub" repo: main with a few commits, then a branch.
ORIGIN="$TMP/origin"
G init -q "$ORIGIN"
commit "$ORIGIN" src/app.js >/dev/null
commit "$ORIGIN" docs/readme.md >/dev/null
FORK=$(commit "$ORIGIN" api/handler.js)
G -C "$ORIGIN" checkout -qb feature
DOCS1=$(commit "$ORIGIN" docs/plan.md)
DOCS2=$(commit "$ORIGIN" docs/notes.md)
SCREEN=$(commit "$ORIGIN" src/page.js)
TEST_ONLY=$(commit "$ORIGIN" src/page.test.js)
G -C "$ORIGIN" checkout -q main
commit "$ORIGIN" src/later-on-main.js >/dev/null # main moves on after the fork
G -C "$ORIGIN" checkout -qb screen-first "$FORK"
commit "$ORIGIN" public/logo.svg >/dev/null
DOCS_AFTER_SCREEN=$(commit "$ORIGIN" docs/after.md)
G -C "$ORIGIN" checkout -qb rename "$FORK"
G -C "$ORIGIN" mv src/app.js docs/app.js && G -C "$ORIGIN" commit -qm "move" && RENAME=$(G -C "$ORIGIN" rev-parse HEAD)
G -C "$ORIGIN" checkout -q main

# Vercel's clone: shallow, one branch, from the repo above.
clone() { # clone BRANCH DIR
  rm -rf "$2"
  G clone -q --depth=10 --branch "$1" "file://$ORIGIN" "$2" 2>/dev/null
  mkdir -p "$2/scripts" && cp "$SCRIPT" "$2/scripts/vercel-ignore.sh"
}
clone feature "$TMP/feature"
clone screen-first "$TMP/screen-first"
clone rename "$TMP/rename"

# run DIR VAR=VALUE...: run the script in DIR with only these Vercel variables; prints exit code
run() {
  local dir=$1
  shift
  (cd "$dir" && env -u VERCEL_ENV -u VERCEL_TARGET_ENV -u VERCEL_GIT_COMMIT_REF \
    -u VERCEL_GIT_COMMIT_SHA -u VERCEL_GIT_PREVIOUS_SHA "$@" bash scripts/vercel-ignore.sh >/dev/null 2>&1)
  echo $?
}
expect() { # expect NAME WANT GOT
  if [[ "$3" == "$2" ]]; then ok "$1"; else fail "$1 (exit $3, want $2)"; fi
}
F="$TMP/feature"
P=(VERCEL_ENV=preview VERCEL_GIT_COMMIT_REF=feature)

# ── production and the default branch always build ──
expect "production builds" 1 "$(run "$F" VERCEL_ENV=production VERCEL_GIT_COMMIT_REF=main VERCEL_GIT_COMMIT_SHA="$DOCS2" VERCEL_GIT_PREVIOUS_SHA="$DOCS1")"
expect "a missing VERCEL_ENV builds" 1 "$(run "$F" VERCEL_GIT_COMMIT_REF=feature VERCEL_GIT_COMMIT_SHA="$DOCS2" VERCEL_GIT_PREVIOUS_SHA="$DOCS1")"
expect "a preview of the default branch builds" 1 "$(run "$F" VERCEL_ENV=preview VERCEL_GIT_COMMIT_REF=main VERCEL_GIT_COMMIT_SHA="$DOCS2" VERCEL_GIT_PREVIOUS_SHA="$DOCS1")"
expect "a custom environment builds" 1 "$(run "$F" "${P[@]}" VERCEL_TARGET_ENV=staging VERCEL_GIT_COMMIT_SHA="$DOCS2" VERCEL_GIT_PREVIOUS_SHA="$DOCS1")"
expect "a missing branch name builds" 1 "$(run "$F" VERCEL_ENV=preview VERCEL_GIT_COMMIT_SHA="$DOCS2" VERCEL_GIT_PREVIOUS_SHA="$DOCS1")"

# ── previews with an earlier build on the branch ──
expect "docs only since the last build skips" 0 "$(run "$F" "${P[@]}" VERCEL_GIT_COMMIT_SHA="$DOCS2" VERCEL_GIT_PREVIOUS_SHA="$DOCS1")"
expect "a screen change since the last build builds" 1 "$(run "$F" "${P[@]}" VERCEL_GIT_COMMIT_SHA="$SCREEN" VERCEL_GIT_PREVIOUS_SHA="$DOCS2")"
expect "a test file inside a screen folder skips" 0 "$(run "$F" "${P[@]}" VERCEL_GIT_COMMIT_SHA="$TEST_ONLY" VERCEL_GIT_PREVIOUS_SHA="$SCREEN")"
expect "a missing commit SHA builds" 1 "$(run "$F" "${P[@]}" VERCEL_GIT_PREVIOUS_SHA="$DOCS1")"
expect "a commit not in the clone builds" 1 "$(run "$F" "${P[@]}" VERCEL_GIT_COMMIT_SHA=1234567890123456789012345678901234567890 VERCEL_GIT_PREVIOUS_SHA="$DOCS1")"
expect "the same commit twice (empty diff) builds" 1 "$(run "$F" "${P[@]}" VERCEL_GIT_COMMIT_SHA="$DOCS2" VERCEL_GIT_PREVIOUS_SHA="$DOCS2")"

# ── previews with no earlier build: compare with where the branch left main ──
expect "first build, docs only since the fork, skips" 0 "$(run "$F" "${P[@]}" VERCEL_GIT_COMMIT_SHA="$DOCS2")"
expect "an all-zero previous SHA counts as none" 0 "$(run "$F" "${P[@]}" VERCEL_GIT_COMMIT_SHA="$DOCS2" VERCEL_GIT_PREVIOUS_SHA=0000000000000000000000000000000000000000)"
expect "first build, screen in an earlier commit, builds" 1 "$(run "$TMP/screen-first" VERCEL_ENV=preview VERCEL_GIT_COMMIT_REF=screen-first VERCEL_GIT_COMMIT_SHA="$DOCS_AFTER_SCREEN")"
expect "a screen file moved out of a screen folder builds" 1 "$(run "$TMP/rename" VERCEL_ENV=preview VERCEL_GIT_COMMIT_REF=rename VERCEL_GIT_COMMIT_SHA="$RENAME")"
expect "a previous SHA missing from the clone falls back to the fork point" 0 "$(run "$F" "${P[@]}" VERCEL_GIT_COMMIT_SHA="$DOCS2" VERCEL_GIT_PREVIOUS_SHA=1234567890123456789012345678901234567890)"
G -C "$F" remote set-url origin "file://$TMP/gone"
expect "first build with no reachable origin builds" 1 "$(run "$F" "${P[@]}" VERCEL_GIT_COMMIT_SHA="$DOCS2")"
G -C "$F" remote set-url origin "file://$ORIGIN"
expect "a missing git repo builds" 1 "$(mkdir -p "$TMP/nogit/scripts" && cp "$SCRIPT" "$TMP/nogit/scripts/" && run "$TMP/nogit" "${P[@]}" VERCEL_GIT_COMMIT_SHA="$DOCS2" VERCEL_GIT_PREVIOUS_SHA="$DOCS1")"

# ── a repo with no web screens never builds previews ──
sed -e "/^SCREEN_PATHS=(/,/^)/c\\
SCREEN_PATHS=()" "$SCRIPT" >"$F/scripts/vercel-ignore.sh"
expect "no screens: a preview skips" 0 "$(run "$F" "${P[@]}" VERCEL_GIT_COMMIT_SHA="$SCREEN" VERCEL_GIT_PREVIOUS_SHA="$DOCS2")"
expect "no screens: production still builds" 1 "$(run "$F" VERCEL_ENV=production VERCEL_GIT_COMMIT_REF=main VERCEL_GIT_COMMIT_SHA="$SCREEN")"

# ── the template's settings block is the only part a repo edits ──
if grep -q '^# ---- Settings for this repo' "$SCRIPT" && grep -q '^production() { build "\$1"; }$' "$SCRIPT"; then
  ok "the template's production rule is build"
else
  fail "the template's production rule is build"
fi

if [[ "$FAILS" -gt 0 ]]; then
  printf '\n%s failed\n' "$FAILS"
  exit 1
fi
printf '\nall passed\n'
