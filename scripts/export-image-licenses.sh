#!/usr/bin/env bash
# Copies the licence files out of images (release asset, .github/workflows/release.yml); fails when one has none.
# Usage: scripts/export-image-licenses.sh <out dir> <name>=<image>[@<platform>] ...
set -euo pipefail
out=$1
shift
for arg in "$@"; do
  name=${arg%%=*} image=${arg#*=} platform=()
  case "$image" in *@linux/*) platform=(--platform "${image##*@}") image=${image%@*} ;; esac
  mkdir -p "$out/$name"
  container=$(docker create ${platform[@]+"${platform[@]}"} "$image")
  docker cp "$container:/usr/share/doc/lab-hub/." "$out/$name"
  docker rm "$container" >/dev/null
  for f in LICENSE legal/THIRD-PARTY-LICENSES.txt legal/packages.tsv legal/SOURCE.md; do
    [ -s "$out/$name/$f" ] || { echo "ERROR: $image has no $f" >&2; exit 1; }
  done
done
