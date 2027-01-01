#!/usr/bin/env bash
# The images of all architectures must ship byte-identical PWA files: behind a load balancer the page can come from one
# replica and its scripts from another. Usage: scripts/check-pwa-files.sh REFERENCE IMAGE...
#   REFERENCE and IMAGE: a directory, a local image, or a registry image as name@sha256:... (add "|linux/arm64" to pick a platform)
# Exit 0: same file names and contents everywhere. Exit 1: difference (listed). Nothing from the images is executed.
set -euo pipefail
[ $# -ge 2 ] || { echo "usage: $0 REFERENCE IMAGE..." >&2; exit 64; }
W="$(mktemp -d)"
container=""
cleanup() { rm -rf "$W"; [ -z "$container" ] || docker rm -f "$container" >/dev/null 2>&1 || true; }
trap cleanup EXIT

sums() { (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256); }

n=0
for source in "$@"; do
  list="$W/$n.txt"
  if [ -d "$source" ]; then
    sums "$source" > "$list"
  else
    platform=()
    [[ "$source" != *"|"* ]] || platform=(--platform "${source#*|}")
    container="$(docker create ${platform[@]+"${platform[@]}"} "${source%%|*}")"
    mkdir "$W/files"
    docker cp -q "$container:/usr/share/lab-hub/pwa/." "$W/files"
    docker rm -f "$container" >/dev/null
    container=""
    sums "$W/files" > "$list"
    rm -rf "$W/files"
  fi
  grep -q ' \./index\.html$' "$list" || { echo "check-pwa-files: no index.html in $source" >&2; exit 1; }
  if [ "$n" -gt 0 ] && ! diff -u --label "$1" --label "$source" "$W/0.txt" "$list"; then
    echo "check-pwa-files: $source ships other PWA files than $1" >&2
    exit 1
  fi
  n=$((n + 1))
done
echo "check-pwa-files: $(wc -l < "$W/0.txt" | tr -d ' ') files, identical in $# sources"
