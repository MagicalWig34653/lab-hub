#!/usr/bin/env bash
# Änderungsliste fürs Image-Label de.labhub.changes (Karte 1C44BE9F): "<sha>|||<Titel>|||<sha>|||<Titel>…", neueste zuerst.
# deploy/swarm/changes.sh liest sie aus dem Image und zeigt update.sh, was zwischen laufender und neuer Version neu ist.
# Aufruf: scripts/image-changes.sh [REV=HEAD] [ANZAHL=40]   (Merge-Commits zählen nicht)
set -euo pipefail
REV="${1:-HEAD}"; N="${2:-40}"
git log --no-merges -n "$N" --format='%h %s' "$REV" | tr -d '\r' |
  awk '{ sha = $1; sub(/^[^ ]* */, ""); gsub(/\|/, "/"); printf "%s%s|||%s", (NR > 1 ? "|||" : ""), sha, $0 } END { print "" }'
