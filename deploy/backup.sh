#!/usr/bin/env bash
# Sicherung von LAB hub (WP-H2): konsistentes Paar aus PostgreSQL-Dump und Objektspeicher mit Hash-Manifest.
#
# Aufruf auf dem Server (Swarm, auch vor der Umstellung auf die neuen Befehle):   deploy/backup.sh
#   Liest Stack und Datenbank aus der .env in der Wurzel (alt: deploy/swarm/stack.env, deploy/.env), sichert Datenbank und Dateien nach
#   ~/labhub-backups/<Datum_Uhrzeit>/.
# Sonst: deploy/backup.sh --out VERZEICHNIS [--objects PFAD] [--without LISTE]
#   --out DIR       Zielverzeichnis der Sicherung; muss neu sein oder leer (es wird nie etwas überschrieben)
#   --objects PFAD  Dateisystem-Objektspeicher (Standard: OBJECT_STORE_FS_PATH). Ohne Pfad: reiner Datenbank-Dump
#                   (OBJECT_STORE=db: die Objekte stecken im Dump)
#   --without LISTE Inhalte weglassen, durch Komma getrennt: files (Dateien), invoice (Rechnungen), dms (Dokumente).
#                   Die Tabellen bleiben erhalten, nur ihre Zeilen fehlen. Grunddaten sind immer dabei.
# Umgebung (nur ohne erkannte Installation): DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASSWORD oder DB_PASSWORD_FILE,
#   optional LH_PG_CONTAINER (siehe deploy/README.md).
#
# Ergebnis in DIR: db.dump (pg_dump -Fc, ein konsistenter Snapshot), objects/ (Kopie des Dateisystem-Speichers),
# manifest.sha256 (SHA-256 je Datei) und manifest.hash (SHA-256 des Manifests; Wert zusätzlich auf der Standardausgabe).
# Reihenfolge: erst Datenbank, dann Objekte. Objekte sind unveränderlich und werden vor ihrer Datenbankzeile geschrieben,
# die Sicherung enthält daher alles, was der Dump referenziert (höchstens zusätzlich später hochgeladene, unreferenzierte Dateien).
# Nicht enthalten, bewusst: SECRET_KEY / Master-Key (SecretBox). Getrennt und an anderem Ort sichern, siehe Hinweis am Ende.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=deploy/backup-common.sh
. "$HERE/backup-common.sh"

OUT=""; OBJECTS="${OBJECT_STORE_FS_PATH:-}"; WITHOUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="${2:?Wert für --out fehlt}"; shift 2 ;;
    --objects) OBJECTS="${2:?Wert für --objects fehlt}"; shift 2 ;;
    --without) WITHOUT="${2:?--without needs a value}"; shift 2 ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unbekannte Option: $1 (siehe --help)" >&2; exit 64 ;;
  esac
done
SKIP=() # pg_dump: rows left out
NO_FILES=0
for part in $(printf '%s' "$WITHOUT" | tr ',' ' '); do
  case "$part" in
    files) NO_FILES=1; SKIP+=(--exclude-table-data=public.object_chunks) ;;
    invoice | dms) SKIP+=("--exclude-table-data=public.${part}_*") ;;
    *) echo "unknown part for --without: $part (files, invoice, dms)" >&2; exit 64 ;;
  esac
done
FILES_FROM="" # Container, aus dem die Dateien der erkannten Installation kopiert werden
if lh_install_detect "$HERE"; then
  OUT="${OUT:-$HOME/labhub-backups/$(date +%Y-%m-%d_%H%M%S)}"
  if [ -z "$OBJECTS" ] && { [ "$LH_OBJECT_STORE" = fs ] || [ "$LH_OBJECT_STORE" = s3 ]; }; then
    FILES_FROM="$(lh_container backend)"
    [ -n "$FILES_FROM" ] || FILES_FROM="$(lh_container worker)"
    [ -n "$FILES_FROM" ] || lh_die "Die Dateien liegen im Volume, aber auf diesem Rechner läuft weder ${LH_STACK}_backend noch ${LH_STACK}_worker."
  fi
fi
if [ -z "${DB_NAME:-}" ]; then
  echo "Hier ist noch kein lab-hub eingerichtet (keine .env in der Wurzel, auch keine alte Env-Datei)." >&2
  echo "Erst einrichten (deploy/swarm/setup.sh) oder Ziel und Datenbank selbst angeben: siehe --help." >&2
  exit 64
fi
[ -n "$OUT" ] || { echo "--out fehlt (siehe --help)" >&2; exit 64; }
lh_check_ident "${DB_NAME:-}"
lh_db_init
if [ "$NO_FILES" = 1 ]; then OBJECTS=""; FILES_FROM=""; fi

if [ -e "$OUT" ] && [ -n "$(ls -A "$OUT" 2> /dev/null)" ]; then lh_die "Zielverzeichnis ist nicht leer: $OUT"; fi
if [ -n "$OBJECTS" ]; then
  [ -d "$OBJECTS" ] || lh_die "Objektspeicher-Pfad ist kein Verzeichnis: $OBJECTS"
  OBJECTS="$(cd "$OBJECTS" && pwd)"
fi
mkdir -p "$OUT"; chmod 700 "$OUT"
OUT="$(cd "$OUT" && pwd)"
if [ -n "$OBJECTS" ]; then
  case "$OUT/" in "$OBJECTS/"*) rm -rf "$OUT"; lh_die "Zielverzeichnis liegt im Objektspeicher" ;; esac
fi
[ "${LH_OBJECT_STORE:-}" != s3 ] || lh_info "Hinweis: Die Dateien im S3-Bucket sind NICHT Teil dieser Sicherung; den Bucket getrennt sichern (docs/ANLEITUNG-S3.md)."
ok=0
trap 'if [ "$ok" -ne 1 ]; then rm -rf "$OUT"; echo "FEHLER: Sicherung abgebrochen, unvollständiges Verzeichnis entfernt" >&2; fi' EXIT

# Free space at the target (exit code 28). The dump of files that do not compress is a little larger than the database.
files_kb=0
if [ -n "$OBJECTS" ]; then files_kb="$(lh_du_kb "$OBJECTS")"
elif [ -n "$FILES_FROM" ]; then files_kb="$(docker exec "$FILES_FROM" du -sk /var/lib/lab-hub/objects | awk '{ print $1 }')"; fi
if db_kb="$(lh_db_kb "$DB_NAME" "$WITHOUT")"; then
  lh_space "$OUT" $(( ${db_kb% *} * 6 / 5 + files_kb )) 0 || { lh_no_space; exit "$LH_NO_SPACE"; }
else
  lh_info "Hinweis: Größe der Datenbank nicht lesbar, der freie Platz wurde nicht geprüft"
fi

# Without compression for the restic repository, which compresses itself and then finds the unchanged parts.
DUMP_LEVEL=(); [ "${LH_DUMP_UNCOMPRESSED:-0}" != 1 ] || DUMP_LEVEL=(-Z0)
lh_info "1/3 Datenbank $DB_NAME sichern (pg_dump, konsistenter Snapshot)"
lh_pg pg_dump -Fc --no-owner ${DUMP_LEVEL[@]+"${DUMP_LEVEL[@]}"} ${SKIP[@]+"${SKIP[@]}"} -d "$DB_NAME" > "$OUT/db.dump"
[ -s "$OUT/db.dump" ] || lh_die "Dump ist leer"

if [ -n "$OBJECTS" ]; then
  lh_info "2/3 Objekte aus $OBJECTS kopieren"
  mkdir -p "$OUT/objects"
  n=0
  while IFS= read -r -d '' f; do
    rel="${f#"$OBJECTS"/}"
    mkdir -p "$OUT/objects/$(dirname "$rel")"
    cp -p "$f" "$OUT/objects/$rel"
    n=$((n + 1))
  done < <(find "$OBJECTS" -path "$OBJECTS/.staging" -prune -o -type f -print0)
  lh_info "    $n Objekte"
elif [ -n "$FILES_FROM" ]; then
  lh_info "2/3 Dateien aus dem Volume kopieren"
  mkdir -p "$OUT/objects"
  docker cp "$FILES_FROM:/var/lib/lab-hub/objects/." "$OUT/objects" || lh_die "Dateien konnten nicht kopiert werden"
  rm -rf "$OUT/objects/.staging"
  lh_info "    $(find "$OUT/objects" -type f | wc -l | tr -d ' ') Dateien"
else
  if [ "$NO_FILES" = 1 ]; then lh_info "2/3 files not selected"; else lh_info "2/3 kein Dateisystem-Speicher (Objekte, falls OBJECT_STORE=db, stecken im Dump)"; fi
fi

lh_info "3/3 Manifest (SHA-256 je Objekt) schreiben"
{
  echo "$(lh_hash "$OUT/db.dump")  db.dump"
  if [ -d "$OUT/objects" ]; then
    while IFS= read -r p; do
      echo "$(lh_hash "$OUT/$p")  $p"
    done < <(cd "$OUT" && find objects -type f | LC_ALL=C sort)
  fi
} > "$OUT/manifest.sha256"
MANIFEST_HASH="$(lh_hash "$OUT/manifest.sha256")"
echo "$MANIFEST_HASH" > "$OUT/manifest.hash"
ok=1

lh_info "Sicherung fertig: $OUT"
lh_info "Manifest-Hash (getrennt vom Archiv notieren, schützt vor Austausch des Manifests):"
echo "$MANIFEST_HASH"
lh_info "WICHTIG: SECRET_KEY / Master-Key (SecretBox) ist NICHT in der Sicherung und gehört nie hinein. Ohne ihn sind"
lh_info "verschlüsselte Werte (Mail-Passwörter, Tokens) nach einem Restore unlesbar. Getrennt an einem anderen Ort sichern."
[ -z "${LH_STACK:-}" ] || lh_info "Anzeigen: docker exec \$(docker ps -qf label=com.docker.swarm.service.name=${LH_STACK}_backend | head -n 1) sh -c 'cat \"\$SECRET_KEY_FILE\"'; echo"
lh_info "Regelmäßig prüfen: deploy/restore.sh $OUT --verify-only"
