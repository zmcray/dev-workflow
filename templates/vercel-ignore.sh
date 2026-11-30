#!/usr/bin/env bash
# Vercel ignoreCommand: build a preview only when a web screen changed.
#
# Vercel runs this from the project's Root Directory before each build.
# Exit 0 skips the deployment; any other exit builds it.
# - Production and the default branch always build.
# - A preview builds only when a file in SCREEN_PATHS changed since the last
#   preview built for its branch.
# - A branch's first preview compares with where the branch left the default
#   branch, when the clone can fetch it. Vercel's clone has no remote, so on
#   Vercel a branch's first preview always builds.
# - Anything uncertain builds: no previous build and no merge base, a failed
#   diff, an empty diff, a missing variable, or any error.
#
# Template: dev-workflow/templates/vercel-ignore.sh. Change only the settings.
set -u

# ---- Settings for this repo ----------------------------------------------
DEFAULT_BRANCH=main
# The files behind the web screens: pages, routes, components, styles, public
# assets and the frontend build config they rely on. Bash patterns, relative
# to the repo root; `*` also matches `/`. Leave the list empty when the repo
# has no web screens: then previews never build.
SCREEN_PATHS=(
  'src/*'
  'app/*'
  'components/*'
  'public/*'
  'index.html'
  'vite.config.*'
  'next.config.*'
  'postcss.config.*'
  'tailwind.config.*'
  'tsconfig*.json'
  'package.json'
  'package-lock.json'
  'pnpm-lock.yaml'
  'bun.lock'
)
# Files inside those paths that never change a screen.
NOT_SCREEN_PATHS=(
  '*.test.*'
  '*.spec.*'
  '*/__tests__/*'
  'app/api/*'
  'src/app/api/*'
)
# What production and the default branch do. Keep `build` unless this repo
# already skipped some production builds before this script existed.
production() { build "$1"; }
# ---------------------------------------------------------------------------

build() { echo "vercel-ignore: building ($1)"; exit 1; }
skip() { echo "vercel-ignore: skipping this preview ($1)"; exit 0; }
is_sha() { [[ "$1" =~ ^[0-9a-f]{40}$ && ! "$1" =~ ^0+$ ]]; }
has_commit() { git cat-file -e "$1^{commit}" 2>/dev/null; }

is_screen() {
  local pattern
  for pattern in ${NOT_SCREEN_PATHS[@]+"${NOT_SCREEN_PATHS[@]}"}; do
    # shellcheck disable=SC2053 # unquoted on purpose: a pattern, not a string
    [[ $1 == $pattern ]] && return 1
  done
  for pattern in ${SCREEN_PATHS[@]+"${SCREEN_PATHS[@]}"}; do
    # shellcheck disable=SC2053
    [[ $1 == $pattern ]] && return 0
  done
  return 1
}

# Where this branch left the default branch, from a shallow fetch of it.
# Needs a remote named origin: Vercel's clone has none, so there this fails
# and the preview builds.
fork_point() {
  local ref=refs/vercel-ignore/default
  local fetch=(git fetch --quiet --no-tags --depth=100 origin "+refs/heads/$DEFAULT_BRANCH:$ref")
  if command -v timeout >/dev/null 2>&1; then fetch=(timeout 60 "${fetch[@]}"); fi
  GIT_TERMINAL_PROMPT=0 "${fetch[@]}" >/dev/null 2>&1 || return 1
  git merge-base "$ref" "$1" 2>/dev/null
}

[ "${VERCEL_ENV:-}" = preview ] || production "target is ${VERCEL_ENV:-unknown}"
[ "${VERCEL_TARGET_ENV:-preview}" = preview ] || build "custom environment ${VERCEL_TARGET_ENV:-}"
ref=${VERCEL_GIT_COMMIT_REF:-}
[ -n "$ref" ] || build "no branch name"
[ "$ref" = "$DEFAULT_BRANCH" ] && production "default branch"
[ ${#SCREEN_PATHS[@]} -gt 0 ] || skip "this repo has no web screens"

head=${VERCEL_GIT_COMMIT_SHA:-}
is_sha "$head" && has_commit "$head" || build "commit not found"
previous=${VERCEL_GIT_PREVIOUS_SHA:-}
if is_sha "$previous" && has_commit "$previous"; then
  base=$previous
  since="since the last preview built for $ref"
else
  base=$(fork_point "$head") || build "no earlier build on $ref and no merge base with $DEFAULT_BRANCH"
  is_sha "$base" || build "no earlier build on $ref and no merge base with $DEFAULT_BRANCH"
  since="since $ref left $DEFAULT_BRANCH"
fi

changed=$(mktemp "${TMPDIR:-/tmp}/vercel-ignore.XXXXXX" 2>/dev/null) || build "no temp file"
trap 'rm -f -- "$changed" 2>/dev/null' EXIT
# Check the diff's own status first: a partial list must never skip a build.
git diff --no-ext-diff --no-textconv --no-renames --name-only -z "$base" "$head" -- \
  > "$changed" 2>/dev/null || build "could not list changed files"
[ -s "$changed" ] || build "no changed files found"
while IFS= read -r -d '' file; do
  is_screen "$file" && build "screen file changed: $file"
done < "$changed"
skip "no screen files changed $since"
