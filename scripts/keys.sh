#!/usr/bin/env bash
#
# keys.sh: one saved home per project for its keys, so a key is asked for once and reused.
#
#   keys.sh [-C <repo>] find NAME                  is it saved? (exit 0 yes, 1 no)
#   keys.sh [-C <repo>] list                       names saved, never values
#   keys.sh [-C <repo>] save NAME [options] [to]   prompt silently, save, then send
#   keys.sh [-C <repo>] send NAME to               send the saved key somewhere else, no prompt
#   keys.sh [-C <repo>] run NAME[,NAME] -- cmd...  run cmd with the saved keys in its environment
#   keys.sh [-C <repo>] path                       the file they are saved in
#
#   options: --starts-with <prefix>  refuse a value that is not this kind of key
#            --replace               overwrite a saved key (a rotation)
#   to:      --gh-secret | --gh-env <environment> | --gh-var
#
# The home is .env.keys in the project's main checkout, found from any of its worktrees. It is not
# .env: frameworks load .env on their own, and a production key there can point local work at
# production. Keys already in .env or .env.local are found too. Values are never printed.
# Rules: rules/keys.md. Runs on macOS /bin/bash 3.2.
set -euo pipefail

die() { printf 'keys: %s\n' "$1" >&2; exit "${2:-2}"; }
usage() { sed -n '3,16p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

REPO=.
if [[ "${1:-}" == -C ]]; then REPO="${2:?-C needs a folder}"; shift 2; fi
CMD="${1:-}"; [[ -n "$CMD" ]] || usage; shift

common=$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || die "$REPO is not in a git repo"
[[ "$(basename "$common")" == .git ]] || die "no main checkout for $REPO"
ROOT=$(dirname "$common")
HOME_FILE="$ROOT/.env.keys"

valid() { [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "not a key name: $1"; }

# holder NAME: the file that holds a non-empty value for it
holder() {
  local f
  for f in "$HOME_FILE" "$ROOT/.env" "$ROOT/.env.local"; do
    [[ -f "$f" ]] && grep -Eq "^(export )?$1=[\"']?[^\"' ]" "$f" && { printf '%s' "$f"; return 0; }
  done
  return 1
}

# value NAME: for use inside this script only
value() {
  local f v
  f=$(holder "$1") || return 1
  v=$(grep -E "^(export )?$1=" "$f" | tail -n1); v="${v#*=}"
  case "$v" in \"*\") v="${v#\"}"; v="${v%\"}" ;; \'*\') v="${v#\'}"; v="${v%\'}" ;; esac
  printf '%s' "$v"
}

store() { # NAME VALUE
  git -C "$ROOT" check-ignore -q .env.keys || die "$ROOT does not ignore .env.keys; add .env.* to its .gitignore first"
  [[ ! -L "$HOME_FILE" ]] || die "$HOME_FILE is a link; not writing to it"
  local tmp
  tmp=$(umask 077; mktemp "$ROOT/.env.keys.XXXXXX")
  if [[ -f "$HOME_FILE" ]]; then grep -vE "^(export )?$1=" "$HOME_FILE" >"$tmp" || true; fi
  printf '%s=%s\n' "$1" "$2" >>"$tmp"
  chmod 600 "$tmp"; mv "$tmp" "$HOME_FILE"
}

send() { # NAME VALUE KIND [ENVIRONMENT]
  case "$3" in
    secret) printf '%s' "$2" | (cd "$ROOT" && gh secret set "$1") >/dev/null || return 1; echo "sent to GitHub secret $1" ;;
    env) printf '%s' "$2" | (cd "$ROOT" && gh secret set "$1" --env "$4") >/dev/null || return 1; echo "sent to GitHub secret $1 in $4" ;;
    var) printf '%s' "$2" | (cd "$ROOT" && gh variable set "$1") >/dev/null || return 1; echo "sent to GitHub variable $1" ;;
  esac
}

case "$CMD" in
  path) echo "$HOME_FILE" ;;
  find)
    [[ $# -eq 1 ]] || usage; valid "$1"
    if f=$(holder "$1"); then echo "$1 is saved in $f"
    else echo "$1 is not saved for $(basename "$ROOT"). Check the places in rules/keys.md before asking."; exit 1; fi ;;
  list)
    for f in "$HOME_FILE" "$ROOT/.env" "$ROOT/.env.local"; do
      [[ -f "$f" ]] || continue
      sed -nE "s/^(export )?([A-Za-z_][A-Za-z0-9_]*)=.*/\\2  ($(basename "$f"))/p" "$f"
    done ;;
  save | send)
    [[ $# -ge 1 ]] || usage
    NAME="$1"; valid "$NAME"; shift
    prefix='' replace=0 kinds=() envs=()
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --starts-with) prefix="${2:?--starts-with needs a prefix}"; shift 2 ;;
        --replace) replace=1; shift ;;
        --gh-secret) kinds+=(secret); envs+=(-); shift ;;
        --gh-var) kinds+=(var); envs+=(-); shift ;;
        --gh-env) kinds+=(env); envs+=("${2:?--gh-env needs an environment}"); shift 2 ;;
        *) die "unknown option (a value never goes on the command line)" ;;
      esac
    done
    if [[ "$CMD" == send ]]; then
      [[ ${#kinds[@]} -gt 0 ]] || die "say where to send it: --gh-secret, --gh-env <environment> or --gh-var"
      v=$(value "$NAME") || die "$NAME is not saved" 1
    elif [[ $replace -eq 0 ]] && f=$(holder "$NAME"); then
      echo "$NAME is already saved in $f. Nothing to paste. (--replace to change it)"
      v=$(value "$NAME")
    else
      printf 'Paste %s (it stays hidden): ' "$NAME" >&2
      IFS= read -rs v || true
      printf '\n' >&2
      v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
      [[ -n "$v" ]] || die "nothing pasted, nothing saved"
      [[ "$v" == "$prefix"* ]] || die "that does not start with $prefix, nothing saved"
      old=$(holder "$NAME") || old=''
      store "$NAME" "$v"
      [[ -z "$old" || "$old" == "$HOME_FILE" ]] || echo "The old value is still in $old, for anything that reads that file directly."
      echo "Saved $NAME for $(basename "$ROOT"). It will not be asked for again on this Mac."
    fi
    # The key is saved before it is sent, so a failed send never means asking again.
    failed=0
    for ((i = 0; i < ${#kinds[@]}; i++)); do
      send "$NAME" "$v" "${kinds[$i]}" "${envs[$i]}" || { echo "keys: could not send $NAME (${kinds[$i]}); it is still saved, so run send again" >&2; failed=1; }
    done
    [[ $failed -eq 0 ]] || exit 3
    echo Done ;;
  run)
    [[ $# -ge 3 && "$2" == -- ]] || usage
    names="$1"; shift 2
    for n in ${names//,/ }; do
      valid "$n"; v=$(value "$n") || die "$n is not saved" 1
      export "$n=$v"
    done
    exec "$@" ;;
  *) usage ;;
esac
