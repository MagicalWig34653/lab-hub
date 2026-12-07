#!/usr/bin/env bash
# Änderungsliste fürs Image-Label de.labhub.changes (Karte 1C44BE9F): "<sha>|||<Titel>|||<sha>|||<Titel>…", neueste zuerst.
# deploy/changes.sh liest sie aus dem Image und zeigt update.sh, was zwischen laufender und neuer Version neu ist.
# Aufruf: scripts/image-changes.sh [REV=HEAD] [ANZAHL=40]   (Merge-Commits zählen nicht)
set -euo pipefail
REV="${1:-HEAD}"; N="${2:-40}"
git log --no-merges -n "$N" --format='%h|||%s' "$REV" | tr -d '\r' | sed 's/|||/\x01/; s/|/\//g; s/\x01/|||/' | paste -sd '#' - | sed 's/#/|||/g'
