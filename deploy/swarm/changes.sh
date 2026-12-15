#!/usr/bin/env bash
# „Was ist neu“: zeigt die Änderungen zwischen laufendem und neuem Image (Label de.labhub.changes, von docker.yml aus
# scripts/image-changes.sh geschrieben). Aufruf: deploy/swarm/changes.sh LAUFENDES_IMAGE NEUES_IMAGE. Gibt nie einen Fehler zurück.
# Abweichung von Todolino (dort gzip-Liste, direkt aus der Registry gelesen): lab-hubs vorhandenes „Was ist neu“ (5480d12)
# bleibt, update.sh beider Betriebsarten ruft dieses Skript auf.
CUR="${1:-}"; NEW="${2:-}"
label() { docker image inspect -f "{{index .Config.Labels \"$2\"}}" "$1" 2>/dev/null | sed -n '1{s/^<no value>$//;p;}'; }
command -v docker >/dev/null 2>&1 || { echo "Keine Änderungsliste (docker fehlt)."; exit 0; }
# Erst die laufende Revision lesen, dann ziehen: bei gleichem Tag (latest) zeigt das lokale Image danach den neuen Stand.
cur_rev="$(label "$CUR" org.opencontainers.image.revision)"
docker pull -q "$NEW" >/dev/null 2>&1 || true   # ohne Zugriff zählt das lokale Image; das Update zieht ohnehin
list="$(label "$NEW" de.labhub.changes)"
[ -n "$list" ] || { echo "Keine Änderungsliste im Image $NEW (älter als diese Funktion oder nicht ladbar)."; exit 0; }
echo "Was ist neu${cur_rev:+ seit ${cur_rev:0:7}}:"
IFS='|' read -r -a parts <<< "${list//|||/|}"
shown=0
for ((i = 0; i + 1 < ${#parts[@]}; i += 2)); do
  sha="${parts[i]}"
  [ -n "$cur_rev" ] && [ "${cur_rev:0:${#sha}}" = "$sha" ] && break
  case "${parts[i+1]}" in "~"*) continue ;; esac   # Merge-Commit: nur zum Abbrechen
  printf '  - %s (%s)\n' "${parts[i+1]}" "$sha"; shown=$((shown + 1))
done
[ "$shown" -gt 0 ] || echo "  Keine neuen Änderungen."
exit 0
