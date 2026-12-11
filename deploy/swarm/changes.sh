#!/usr/bin/env bash
# „Was ist neu“: zeigt die Änderungen zwischen laufendem und neuem Image (Label de.labhub.changes, von docker.yml aus
# scripts/image-changes.sh geschrieben). Aufruf: deploy/swarm/changes.sh LAUFENDES_IMAGE NEUES_IMAGE. Gibt nie einen Fehler zurück.
# Abweichung von Todolino (dort gzip-Liste, direkt aus der Registry gelesen): lab-hubs vorhandenes „Was ist neu“ (5480d12)
# bleibt, update.sh beider Betriebsarten ruft dieses Skript auf.
CUR="${1:-}"; NEW="${2:-}"
label() { docker image inspect -f "{{index .Config.Labels \"$2\"}}" "$1" 2>/dev/null | head -n 1 | sed 's/^<no value>$//'; }
command -v docker >/dev/null 2>&1 || { echo "Keine Änderungsliste (docker fehlt)."; exit 0; }
list="$(label "$NEW" de.labhub.changes)"
if [ -z "$list" ] && ! docker image inspect "$NEW" >/dev/null 2>&1; then
  docker pull -q "$NEW" >/dev/null 2>&1 || true   # Ziel-Image vorab ziehen, damit das Label lesbar ist (Update zieht es ohnehin)
  list="$(label "$NEW" de.labhub.changes)"
fi
[ -n "$list" ] || { echo "Keine Änderungsliste im Image $NEW (älter als diese Funktion oder nicht ladbar)."; exit 0; }
cur_rev="$(label "$CUR" org.opencontainers.image.revision)"
echo "Was ist neu${cur_rev:+ seit ${cur_rev:0:7}}:"
IFS='|' read -r -a parts <<< "${list//|||/|}"
shown=0
for ((i = 0; i + 1 < ${#parts[@]}; i += 2)); do
  sha="${parts[i]}"
  [ -n "$cur_rev" ] && [ "${cur_rev:0:${#sha}}" = "$sha" ] && break
  printf '  - %s (%s)\n' "${parts[i+1]}" "$sha"; shown=$((shown + 1))
done
[ "$shown" -gt 0 ] || echo "  Keine neuen Änderungen."
exit 0
