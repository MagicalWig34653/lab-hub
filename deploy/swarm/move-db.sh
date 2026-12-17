#!/usr/bin/env bash
# Move the PostgreSQL of the stack to another Swarm node: backup with test restore, checked copy to a new volume on the
# target node (db.sh), then move the node label labhub-db and switch over. lab-hub is not reachable while this runs; the old
# volume stays on the old node as the way back. Run on a manager.
#
# Usage: deploy/swarm/move-db.sh NODE [--env-file FILE] [--yes] [--files-shared]
#   NODE            hostname or id of the target node (docker node ls)
#   --files-shared  the files (OBJECT_STORE=fs, or older files with s3) are on storage every node sees; without it the move is refused
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TARGET=""; ENV_FILE=""; YES=0; SHARED=0
# shellcheck source=secrets.sh
. "$SCRIPT_DIR/secrets.sh"
while [ $# -gt 0 ]; do
  case "$1" in
    --env-file) need_value "$@"; ENV_FILE="$2"; shift 2 ;;
    --yes|-y) YES=1; shift ;;
    --files-shared) SHARED=1; shift ;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unbekannte Option: $1 (siehe --help)" >&2; exit 64 ;;
    *) [ -z "$TARGET" ] || { echo "nur ein Zielknoten" >&2; exit 64; }; TARGET="$1"; shift ;;
  esac
done
[ -n "$TARGET" ] || { echo "Zielknoten fehlt: deploy/swarm/move-db.sh KNOTEN (docker node ls)" >&2; exit 64; }

say() { printf '[move-db] %s\n' "$*"; }
die() { echo "[move-db] Fehler: $*" >&2; exit 1; }
# shellcheck source=db.sh
. "$SCRIPT_DIR/db.sh"
# shellcheck source=lock.sh
. "$SCRIPT_DIR/lock.sh"

ENV_FILE="${ENV_FILE:-$(env_default_file "$REPO_ROOT")}"
[ -f "$ENV_FILE" ] || die "Env-Datei fehlt: $ENV_FILE (zuerst deploy/swarm/setup.sh)"
set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a
STACK="${LABHUB_STACK:-labhub}"; export STACK
db_in_stack || die "Die Datenbank läuft nicht im Stack (DB_IN_STACK=false); ein Umzug ist Sache ihres Betreibers."
[ -z "${DB_SWITCH:-}" ] || die "Ein Upgrade oder Umzug wurde unterbrochen (DB_SWITCH=$DB_SWITCH in $ENV_FILE); zuerst beheben (docs/DEPLOYMENT.md)."
# The backup service moves with the database; with files in a node-local volume it would back up an empty directory.
{ [ "${OBJECT_STORE:-db}" != fs ] && [ "${OBJECT_STORE:-db}" != s3 ]; } || [ "$SHARED" = 1 ] || die "OBJECT_STORE=${OBJECT_STORE:-db} (Dateien im Volume, bei s3 die älteren): nur möglich, wenn die Dateien auf einem Speicher liegen, den jeder Knoten sieht (z. B. NFS); dann mit --files-shared."

NODE="$(docker node inspect "$TARGET" --format '{{.Description.Hostname}}' 2> /dev/null)" || die "Knoten $TARGET gibt es nicht (docker node ls)"
[ "$(docker node inspect "$TARGET" --format '{{.Status.State}} {{.Spec.Availability}}')" = "ready active" ] || die "Knoten $NODE ist nicht bereit (docker node ls)"
CURRENT="$(db_node_of "${STACK}_db")"
[ -n "$CURRENT" ] || die "Die Datenbank (${STACK}_db) läuft nicht; erst beheben: docker service ps ${STACK}_db"
[ "$CURRENT" != "$NODE" ] || die "Die Datenbank läuft schon auf $NODE."

db_defaults
cat <<EOF
Datenbank:  ${STACK}_db (PostgreSQL ${PG_MAJOR}) von $CURRENT nach $NODE
Vorher:     Sicherung mit Test-Restore nach ${BACKUP_TARGET}
Währenddessen ist lab-hub nicht erreichbar. Das Volume auf $CURRENT bleibt als Rückweg liegen.
EOF
case "$BACKUP_TARGET" in /*) ;; *) echo "Hinweis: Das Sicherungs-Volume ${BACKUP_TARGET} liegt auf $CURRENT; neue Sicherungen entstehen auf $NODE. Die alten bleiben dort und werden nicht mehr aufgeräumt; wenn nicht mehr gebraucht, auf $CURRENT: docker volume rm ${STACK}_${BACKUP_TARGET}" ;; esac
# Host paths the backup service needs must exist on the target node, or backups would stop there.
for path in "$BACKUP_TARGET" "${OBJECT_STORE_SOURCE:-}"; do
  case "$path" in /*) ;; *) continue ;; esac
  [ "$BACKUP_ENABLED" = true ] || continue
  db_job pathcheck "postgres:$PG_MAJOR" true --constraint "node.hostname == $NODE" --mount "type=bind,source=$path,target=/check" > /dev/null \
    || die "Auf $NODE fehlt das Verzeichnis $path (dort anlegen, dann erneut)."
done
if [ "$YES" != 1 ]; then
  printf 'Jetzt umziehen? [y/N] '
  read -r answer || answer=""
  case "$answer" in y|Y|yes|j|J|ja) ;; *) echo "Abgebrochen, nichts geändert."; exit 1 ;; esac
fi

lock_acquire move-db.sh "${LABHUB_IMAGE_TAG:-latest}" || { if lock_read; then lock_report >&2; fi; die "Deploy-Sperre nicht erhalten"; }
trap 'lock_release_own || true' EXIT

db_on_switch() { db_label "$CURRENT" "$NODE"; }
db_on_rollback() { db_label "$NODE" "$CURRENT"; }
db_replace "$ENV_FILE" "$PG_MAJOR" "$NODE" || die "Umzug nicht durchgeführt (Meldung oben)."
say "Fertig: die Datenbank läuft auf $NODE. Prüfen: docker service ps ${STACK}_db"
