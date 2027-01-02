#!/usr/bin/env bash
# The page and every script and style it names must load, whichever replica answers.
# Usage: scripts/check-start-files.sh BASE_URL [ROUNDS]     every request opens a new connection, so the swarm spreads them
# Exit 0: everything answered with 200. Exit 1: a file is missing or the page names no files.
set -euo pipefail
base="${1:?usage: $0 BASE_URL [ROUNDS]}" rounds="${2:-10}"
checked=0
for ((i = 0; i < rounds; i++)); do
  page="$(curl -fsS --max-time 5 "$base/")" || { echo "check-start-files: no page from $base" >&2; exit 1; }
  files="$(grep -oE '_app/immutable/[A-Za-z0-9_./-]+\.(js|css)' <<< "$page" | sort -u)" || { echo "check-start-files: the page names no start files" >&2; exit 1; }
  while read -r file; do
    code="$(curl -s --max-time 5 -o /dev/null -w '%{http_code}' "$base/$file" < /dev/null)" || true
    [ "$code" = 200 ] || { echo "check-start-files: $file answered $code (round $((i + 1)))" >&2; exit 1; }
    checked=$((checked + 1))
  done <<< "$files"
done
echo "check-start-files: $checked requests in $rounds rounds, all 200"
