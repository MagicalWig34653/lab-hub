#!/usr/bin/env bash
# Änderungsliste fürs Image-Label de.labhub.changes (Karte 1C44BE9F): "<sha>|||<Titel>|||<sha>|||<Titel>…", neueste zuerst.
# deploy/swarm/changes.sh liest sie aus dem Image und zeigt update.sh, was zwischen laufender und neuer Version neu ist.
# Merge-Commits stehen mit "~" vor dem Titel drin: die laufende Revision ist meist einer (changes.sh bricht dort ab, zeigt
# sie aber nicht). Reihenfolge je Stand auf main: erst er, dann alles, was er mitgebracht hat. So steht vor jedem Stand
# genau das, was nach ihm kam; --topo-order allein verliert Commits, wenn ein Branch main hereingeholt hat (Karte B7D7B864).
# Aufruf: scripts/image-changes.sh [REV=HEAD] [ANZAHL=80]
set -euo pipefail
REV="${1:-HEAD}"; N="${2:-80}"
git log --first-parent -n "$N" --format=%H "$REV" |
  while read -r h; do
    # Ohne Vorgänger (erster Commit, Grenze eines flachen Klons): nur er selbst.
    if git rev-parse -q --verify "$h^1" >/dev/null; then git log --topo-order --format='%h%x09%p%x09%s' "$h^1..$h"
    else git log -1 --format='%h%x09%p%x09%s' "$h"; fi
  done | tr -d '\r' |
  awk -F '\t' -v n="$N" 'NR <= n { sha = $1; merge = ($2 ~ / /); t = $0; sub(/^[^\t]*\t[^\t]*\t/, "", t); gsub(/\|/, "/", t)
    printf "%s%s|||%s%s", (NR > 1 ? "|||" : ""), sha, (merge ? "~" : ""), t } END { print "" }'
