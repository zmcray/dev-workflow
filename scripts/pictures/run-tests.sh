#!/usr/bin/env bash
# Runs every scripts/pictures/*.test.sh and fails if any fails. CI calls this one script,
# so a later picture tool adds its own test file here without touching CI.
set -euo pipefail
dir="$(cd "$(dirname "$0")" && pwd)"
shopt -s nullglob
tests=("$dir"/*.test.sh)
if [ "${#tests[@]}" -eq 0 ]; then
  echo "pictures: no *.test.sh files found in $dir" >&2
  exit 1
fi
failed=()
for t in "${tests[@]}"; do
  echo "== pictures: $(basename "$t")"
  if ! bash "$t"; then
    failed+=("$(basename "$t")")
  fi
done
if [ "${#failed[@]}" -gt 0 ]; then
  echo "pictures: failed: ${failed[*]}" >&2
  exit 1
fi
echo "pictures: ${#tests[@]} test file(s) passed"
