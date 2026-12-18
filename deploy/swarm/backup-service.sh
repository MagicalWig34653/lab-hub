#!/usr/bin/env bash
# Scheduled backup inside the stack (service `backup`, stack.backup.yaml): every BACKUP_INTERVAL_HOURS run deploy/backup.sh
# into BACKUP_DIR, check it with deploy/restore.sh --verify-only (test restore into a throw-away database) and keep the newest
# BACKUP_KEEP checked backups. Only a checked backup gets the plain <date>_<time> name (UTC); `.ungeprueft` is one whose test
# restore failed. The newest checked backup decides when the next one is due (also after a restart). Success and failure are
# also written into the database table backup_status, from which the app warns the operator.
# The app can ask for a backup now (backup_status.requested_at) and, with BACKUP_USE_SETTINGS=1, chooses its content
# (backup_settings.excluded). Jobs before an upgrade or node move leave that variable unset and always save everything.
# Environment: DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASSWORD(_FILE), OBJECT_STORE_FS_PATH (only with files),
# BACKUP_DIR (/backups), BACKUP_INTERVAL_HOURS (24), BACKUP_KEEP (14), BACKUP_ONCE=1 (one cycle, then exit; tests and jobs).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../backup-common.sh
. "$HERE/backup-common.sh"

DIR="${BACKUP_DIR:-/backups}"
INTERVAL=$(( ${BACKUP_INTERVAL_HOURS:-24} * 3600 ))
KEEP="${BACKUP_KEEP:-14}"
RETRY_SECONDS="${BACKUP_RETRY_SECONDS:-900}"
STAMP='[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}'
# Fixed name, so a killed run leaves at most this one database behind.
SCRATCH="$(printf '%.40s' "${DB_NAME:-labhub}")_verify_backup"

say() { echo "[backup $(date -u +%H:%M:%SZ)] $*"; }
nap() { sleep "$1" & wait $!; }
trap 'exit 0' TERM INT

# Names in DIR matching the pattern, oldest first.
list() { find "$DIR" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | grep -E "^$1\$" | LC_ALL=C sort; }
due() {
  local newest; newest="$(list "$STAMP" | tail -n 1)"
  [ -z "$newest" ] || [ $(( $(date +%s) - $(stat -c %Y "$DIR/$newest") )) -ge "$INTERVAL" ]
}
database_has_tables() {
  local n; n="$(lh_sql "$DB_NAME" "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'" 2>/dev/null)" || return 1
  [ "${n:-0}" -gt 0 ]
}
# Keeps the newest $2 directories matching $1.
prune() {
  list "$1" | head -n "-$2" | while IFS= read -r old; do rm -rf "${DIR:?}/$old" "${DIR:?}/$old.ohne"; say "entfernt: $old"; done
}
# Best effort: a database without the table (older image) does not stop backups.
report() { lh_sql "$DB_NAME" "UPDATE backup_status SET $1" > /dev/null 2>&1; }
# Name of a checked backup and what it was saved without (kept in <name>.ohne next to it, for restarts).
report_latest() {
  local without=""
  [ ! -f "$DIR/$1.ohne" ] || without="$(tr -cd 'a-z,' < "$DIR/$1.ohne")"
  report "latest_name = '$1', latest_excluded = '$without'"
}
# After a restart or a restored database: the newest checked backup on disk counts.
report_newest() {
  local newest; newest="$(list "$STAMP" | tail -n 1)"
  [ -n "$newest" ] || return 0
  report "last_success_at = greatest(coalesce(last_success_at, '-infinity'), to_timestamp($(stat -c %Y "$DIR/$newest")))" || return 1
  report_latest "$newest" || say "Hinweis: Name der Sicherung nicht in der Datenbank vermerkt"
}
# Parts the operator switched off (csv of files, invoice, dms). Empty without the table or for jobs.
excluded() {
  [ "${BACKUP_USE_SETTINGS:-0}" = 1 ] || return 0
  lh_sql "$DB_NAME" "SELECT excluded FROM backup_settings" 2>/dev/null | tr -cd 'a-z,'
}
requested() { [ "$(lh_sql "$DB_NAME" "SELECT requested_at IS NOT NULL FROM backup_status" 2>/dev/null)" = t ]; }
# Sleeps up to $1 seconds, ending early when the app asks for a backup.
pause() {
  local left="$1"
  while [ "$left" -gt 0 ]; do
    nap 5; left=$(( left - 5 ))
    ! requested || return 0
  done
}
failed() { # backup|verify
  report "last_failure_at = now(), failure = '$1'" || say "Hinweis: Stand nicht in der Datenbank vermerkt"
}
run_once() {
  local name out without
  report "requested_at = NULL, running_since = now()"
  without="$(excluded)"
  name="$(date -u +%Y-%m-%d_%H%M%S)"
  while [ -e "$DIR/$name" ]; do sleep 1; name="$(date -u +%Y-%m-%d_%H%M%S)"; done
  out="$DIR/$name.neu"
  rm -rf "${DIR:?}/.work"; mkdir -p "$DIR/.work"
  find "$DIR" -mindepth 1 -maxdepth 1 -type d -name '*.neu' -exec rm -rf {} +
  if ! bash "$HERE/backup.sh" --out "$out" ${without:+--without "$without"}; then say "FEHLER: Sicherung fehlgeschlagen"; failed backup; return 1; fi
  lh_sql postgres "DROP DATABASE IF EXISTS $SCRATCH" > /dev/null 2>&1
  if ! TMPDIR="$DIR/.work" bash "$HERE/restore.sh" "$out" --verify-only --scratch-db "$SCRATCH"; then
    mv "$out" "$DIR/$name.ungeprueft"; prune "$STAMP\\.ungeprueft" 1
    say "FEHLER: Test-Restore fehlgeschlagen, $name.ungeprueft zählt nicht als Sicherung"
    failed verify
    return 1
  fi
  rm -rf "${DIR:?}/.work"
  mv "$out" "$DIR/$name"
  [ -z "$without" ] || printf '%s\n' "$without" > "$DIR/$name.ohne"
  say "Sicherung geprüft: $name"
  report "last_success_at = now(), failure = NULL" || say "Hinweis: Stand nicht in der Datenbank vermerkt"
  report_latest "$name"
  prune "$STAMP" "$KEEP"
}

lh_db_init
mkdir -p "$DIR" && chmod 700 "$DIR"
say "Ziel $DIR, alle $(( INTERVAL / 3600 )) h, behält $KEEP geprüfte Sicherungen"
waiting=0
reported=0
# A run killed half way must not show as running for ever.
[ "${BACKUP_ONCE:-0}" = 1 ] || report "running_since = NULL"
while :; do
  [ "$reported" = 1 ] || ! report_newest || reported=1
  if due || requested; then
    if database_has_tables; then
      waiting=0
      ok=0; run_once || ok=1
      report "running_since = NULL"
      if [ "$ok" != 0 ]; then
        [ "${BACKUP_ONCE:-0}" != 1 ] || exit 1
        say "nächster Versuch in $(( RETRY_SECONDS / 60 )) Minuten"; pause "$RETRY_SECONDS"; continue
      fi
    else
      [ "$waiting" = 1 ] || say "Datenbank nicht erreichbar oder noch leer, warte"
      waiting=1
    fi
  fi
  [ "${BACKUP_ONCE:-0}" != 1 ] || exit 0
  pause 60
done
