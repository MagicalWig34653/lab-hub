#!/usr/bin/env bash
# Restore a backup of the service <stack>_backup (or of deploy/backup.sh) into the running stack: database and files.
# Runs on a manager; the backup is read on the node the database is pinned to, wherever that is.
#
# Usage: deploy/swarm/restore.sh --list
#        deploy/swarm/restore.sh NAME|PATH [--env-file FILE] [--skip-backup] [--yes]
#   --list          show the checked backups in BACKUP_TARGET, newest last
#   NAME            a backup from that list, e.g. 2026-12-31_020000
#   PATH            absolute directory of a backup on the node of the database (e.g. copied there from another server)
#   --skip-backup   do not save the current state first (only when it is broken or empty)
#   --yes           do not ask for confirmation
#
# Order: check the free space, stop the application, back up the current state, check the hashes of the backup, restore it into a fresh database
# (new volume), switch over, migrate to the running version, start. If anything fails before the switch, the old state keeps
# running. The old volume stays. Files are only added, never removed. With OBJECT_STORE=s3 the bucket is not part of a
# backup: it has to be there (docs/ANLEITUNG-S3.md). SECRET_KEY must be the one the backup was made with.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SOURCE=""; ENV_FILE=""; YES=0; LIST=0; SKIP_BACKUP=0
# shellcheck source=secrets.sh
. "$SCRIPT_DIR/secrets.sh"
while [ $# -gt 0 ]; do
  case "$1" in
    --list) LIST=1; shift ;;
    --env-file) need_value "$@"; ENV_FILE="$2"; shift 2 ;;
    --skip-backup) SKIP_BACKUP=1; shift ;;
    --yes|-y) YES=1; shift ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unbekannte Option: $1 (siehe --help)" >&2; exit 64 ;;
    *) [ -z "$SOURCE" ] || { echo "nur eine Sicherung angeben" >&2; exit 64; }; SOURCE="$1"; shift ;;
  esac
done
[ "$LIST" = 1 ] || [ -n "$SOURCE" ] || { echo "Welche Sicherung? Vorhandene zeigt: deploy/swarm/restore.sh --list" >&2; exit 64; }

START_TIME=$(date +%s)
elapsed() { local t=$(( $(date +%s) - START_TIME )); printf '%02d:%02d' $((t / 60)) $((t % 60)); }
say() { printf '[%s] %s\n' "$(elapsed)" "$*"; }
die() { echo "[$(elapsed)] Fehler: $*" >&2; exit 1; }
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"
# shellcheck source=db.sh
. "$SCRIPT_DIR/db.sh"
# shellcheck source=lock.sh
. "$SCRIPT_DIR/lock.sh"

ENV_FILE="${ENV_FILE:-$(env_default_file "$REPO_ROOT")}"
[ -f "$ENV_FILE" ] || die "Env-Datei fehlt: $ENV_FILE (zuerst deploy/swarm/setup.sh)"
load_env() {
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a
}
load_env
STACK="${LABHUB_STACK:-labhub}"; export STACK
db_in_stack || die "Die Datenbank läuft nicht im Stack (DB_IN_STACK=false). Zurückspielen: deploy/restore.sh (docs/DEPLOYMENT.md)."
[ -z "${DB_SWITCH:-}" ] || die "Ein Wechsel der Datenbank wurde unterbrochen (DB_SWITCH=$DB_SWITCH in $ENV_FILE); zuerst beheben (docs/DEPLOYMENT.md)."
db_defaults
NODE="$(db_node_of "${STACK}_db")"
[ -n "$NODE" ] || die "Die Datenbank (${STACK}_db) läuft nicht; erst beheben: docker service ps ${STACK}_db"

STAMP='[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}'
backup_names() {
  db_job backuplist "postgres:$PG_MAJOR" 'ls -1 /backups' --constraint "$BACKUP_CONSTRAINT" --mount "$(db_mount "$BACKUP_TARGET" /backups),readonly" \
    | grep -E "^$STAMP\$" | LC_ALL=C sort || true
}
if [ "$LIST" = 1 ]; then
  names="$(backup_names)"
  [ -n "$names" ] || { echo "Noch keine geprüfte Sicherung in $BACKUP_TARGET auf Knoten $NODE."; exit 0; }
  echo "Geprüfte Sicherungen in $BACKUP_TARGET auf Knoten $NODE (Datum und Uhrzeit in UTC, neueste zuletzt):"
  sed 's/^/  /' <<< "$names"
  exit 0
fi

case "$SOURCE" in
  /*) [[ "$SOURCE" =~ ^/[A-Za-z0-9_./-]+$ ]] || die "Pfad ohne Leer- und Sonderzeichen angeben: $SOURCE"
      MOUNT="type=bind,source=${SOURCE%/},target=/restore,readonly"; DIR=/restore ;;
  *) [[ "$SOURCE" =~ ^$STAMP$ ]] || die "Keine Sicherung mit diesem Namen: $SOURCE (vorhandene zeigt --list)"
     MOUNT="$(db_mount "$BACKUP_TARGET" /restore),readonly"; DIR="/restore/$SOURCE" ;;
esac
db_job restorecheck "postgres:$PG_MAJOR" "test -s '$DIR/db.dump' && test -s '$DIR/manifest.sha256' && test -s '$DIR/manifest.hash'" \
  --constraint "$BACKUP_CONSTRAINT" --mount "$MOUNT" > /dev/null 2>&1 \
  || die "Auf Knoten $NODE liegt unter $SOURCE keine vollständige Sicherung (vorhandene zeigt --list). Nichts geändert."

cat <<EOF
Sicherung:  $SOURCE (auf Knoten $NODE)
Ziel:       ${STACK}_db, die Datenbank bekommt genau den Stand der Sicherung. Alles, was danach eingegeben wurde, fehlt dann.
Vorher:     $([ "$SKIP_BACKUP" = 1 ] && echo "keine Sicherung des jetzigen Stands (--skip-backup)" || echo "der jetzige Stand wird gesichert")
Währenddessen ist lab-hub nicht erreichbar. Das bisherige Volume bleibt liegen.
EOF
[ "${OBJECT_STORE:-db}" != s3 ] || echo "Dateien im S3-Bucket gehören nicht zur Sicherung; der Bucket $S3_BUCKET muss vorhanden sein."
if [ "$YES" != 1 ]; then
  printf 'Jetzt zurückspielen? [j/N] '
  read -r answer || answer=""
  case "$answer" in y|Y|yes|j|J|ja) ;; *) echo "Abgebrochen, nichts geändert."; exit 1 ;; esac
fi

lock_acquire restore.sh "${LABHUB_IMAGE_TAG:-latest}" || { if lock_read; then lock_report >&2; fi; die "Deploy-Sperre nicht erhalten"; }
LOCK_HANDED=0
trap '[ "$LOCK_HANDED" = 1 ] || lock_release_own || true' EXIT

# Runs in a job on the node of the database, against the empty db-next. deploy/restore.sh checks every hash first.
restore_script() {
  cat <<'RESTORE'
set -euo pipefail
for i in $(seq 1 180); do pg_isready -q -h "$DB_HOST" -U "$DB_USER" -d "$DB_NAME" && break; sleep 2; done
args=(); tmp=""
if [ -n "${OBJECTS:-}" ]; then
  tmp="$OBJECTS/.restore"; rm -rf "$tmp"; args=(--objects "$tmp")
elif [ -n "$(ls -A "$RESTORE_DIR/objects" 2>/dev/null)" ]; then
  echo "Die Sicherung enthält Dateien, der Stack speichert sie aber in der Datenbank (OBJECT_STORE)."; exit 1
fi
rc=0
bash /lh/restore.sh "$RESTORE_DIR" --db "$DB_NAME" ${args[@]+"${args[@]}"} || rc=$?
if [ "$rc" = 0 ] && [ -n "$tmp" ] && [ -d "$tmp" ]; then
  added=0
  while IFS= read -r -d '' f; do
    rel="${f#"$tmp"/}"
    [ ! -e "$OBJECTS/$rel" ] || continue
    d="$OBJECTS/$(dirname "$rel")"; mkdir -p "$d"
    mv "$f" "$OBJECTS/$rel"; added=$((added + 1))
  done < <(find "$tmp" -type f -print0)
  rm -rf "$tmp"
  chown -R 10001:10001 "$OBJECTS" # the user of the application images; a copied backup may have lost it
  echo "Dateien ergänzt: $added"
fi
[ -z "$tmp" ] || rm -rf "$tmp"
exit "$rc"
RESTORE
}
db_fill() { # IMAGE
  local args=()
  db_script_args || return 1
  args=("${DB_SCRIPT_ARGS[@]}")
  if [ -n "$BACKUP_OBJECTS_PATH" ]; then
    args+=(--mount "$(db_mount "${OBJECT_STORE_SOURCE:-labhub-objects}" "$BACKUP_OBJECTS_PATH")" --env "OBJECTS=$BACKUP_OBJECTS_PATH")
  fi
  db_job dbrestore "$1" "$(restore_script)" "${args[@]}" --mount "$MOUNT" --constraint "$BACKUP_CONSTRAINT" \
    --env RESTORE_DIR="$DIR" --env DB_HOST=db-next --env DB_NAME="${DB_NAME:-labhub}" --env DB_USER="${DB_USER:-labhub}" \
    --env DB_PASSWORD_FILE=/run/secrets/db_password
}
# Before anything is stopped: does the backup fit next to the running database, and its files into their place?
db_fill_space() {
  local args=() objects=""
  db_script_args || return 1
  args=("${DB_SCRIPT_ARGS[@]}")
  if [ -n "$BACKUP_OBJECTS_PATH" ]; then
    args+=(--mount "$(db_mount "${OBJECT_STORE_SOURCE:-labhub-objects}" "$BACKUP_OBJECTS_PATH"),readonly")
    objects="--objects $BACKUP_OBJECTS_PATH"
  fi
  db_job restorespace "postgres:$PG_MAJOR" "exec bash /lh/restore.sh '$DIR' --space-only $objects" "${args[@]}" --mount "$MOUNT" \
    --constraint "$BACKUP_CONSTRAINT" --env DB_HOST="${DB_HOST:-db}" --env DB_NAME="${DB_NAME:-labhub}" --env DB_USER="${DB_USER:-labhub}" \
    --env DB_PASSWORD_FILE=/run/secrets/db_password
}
# In a sub-shell: the values set here must not reach the deploy below. BACKUP_KEEP: the backup before the restore must not
# push the chosen one out of the list.
if ! (export DB_SKIP_BACKUP="$SKIP_BACKUP" DB_KEEP_STOPPED=1 BACKUP_KEEP=999; db_replace "$ENV_FILE" "$PG_MAJOR" ""); then
  die "Nicht zurückgespielt (Meldung oben). Der bisherige Stand läuft weiter."
fi

say "Auf die laufende Version bringen (Migration) und starten"
unset PG_MAJOR DB_VOLUME DB_DATA_DIR
load_env
LOCK_HANDED=1 # swarm-deploy.sh takes the lock over and releases it
if ! LABHUB_DEPLOY_LOCK_TOKEN="$LOCK_TOKEN" "$REPO_ROOT/scripts/swarm-deploy.sh"; then
  die "Die Sicherung ist zurückgespielt, aber lab-hub startet damit nicht (Meldung oben). Zurück: den vorher gesicherten Stand zurückspielen (--list), oder mit einer neueren Version starten: deploy/swarm/update.sh"
fi
wait_for_rollout "${STACK}_backend" 600
wait_for_pinned_rollout "${STACK}_worker" 600
check_ready "${PUBLIC_URL:-}" "${BACKEND_PORT:-8080}" "$STACK" || die "Zurückgespielt, aber lab-hub meldet sich nicht bereit: docker service logs ${STACK}_backend --tail 50"
check_object_store "$STACK" || die "Zurückgespielt, aber der S3-Speicher antwortet nicht (docs/ANLEITUNG-S3.md)."
say "Fertig: lab-hub läuft mit dem Stand der Sicherung $SOURCE."
