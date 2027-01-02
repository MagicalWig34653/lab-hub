#!/usr/bin/env bash
# Scheduled backup inside the stack (service `backup`, stack.backup.yaml): every BACKUP_INTERVAL_HOURS run deploy/backup.sh
# into BACKUP_DIR, check it with deploy/restore.sh --verify-only (test restore into a throw-away database) and keep the newest
# BACKUP_KEEP checked backups. Only a checked backup gets the plain <date>_<time> name (UTC); `.ungeprueft` is one whose test
# restore failed. The newest checked backup decides when the next one is due (also after a restart). Success and failure are
# also written into the database table backup_status, from which the app warns the operator.
# Interval and count stored in the app win over BACKUP_INTERVAL_HOURS and BACKUP_KEEP (BACKUP_USE_SETTINGS=1, read at every
# look). With a confirmed repository (card 79785115) there is exactly one checked backup on the server: the old one goes before
# the next one is written, but only after backup-upload answered that its copy is at the target (waits BACKUP_RELEASE_WAIT
# seconds). Without an answer the old one stays and the new one must fit beside it. Jobs never remove anything in this mode.
# A clock behind the newest backup stops everything: nothing is written or removed.
# The app can ask for a backup now (backup_status.requested_at) and, with BACKUP_USE_SETTINGS=1, chooses its content
# (backup_settings.excluded). Jobs before an upgrade or node move leave that variable unset and always save everything.
# Before every run it measures the free space at the target and on the disk of the database; with too little it does not start,
# reports the numbers and tries again after BACKUP_RETRY_SECONDS. In between it measures every hour, so the app warns early.
# A run that fails or is stopped leaves nothing half done behind; what a kill leaves is removed at the next start.
# Environment: DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASSWORD(_FILE), OBJECT_STORE_FS_PATH (only with files),
# BACKUP_DIR (/backups), BACKUP_INTERVAL_HOURS (24), BACKUP_KEEP (14), BACKUP_ONCE=1 (one cycle, then exit; tests and jobs),
# BACKUP_SPACE_ONLY=1 (only say whether there is room for a backup, then exit; exit code 28 when not).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../backup-common.sh
. "$HERE/backup-common.sh"

DIR="${BACKUP_DIR:-/backups}"
INTERVAL=$(( ${BACKUP_INTERVAL_HOURS:-24} * 3600 ))
KEEP="${BACKUP_KEEP:-14}"
RETRY_SECONDS="${BACKUP_RETRY_SECONDS:-900}"
RELEASE_WAIT="${BACKUP_RELEASE_WAIT:-300}"
ONE=0 # 1: copies go into a repository at the target
STAMP='[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}'
# Fixed name, so a killed run leaves at most this one database behind.
SCRATCH="$(printf '%.40s' "${DB_NAME:-labhub}")_verify_backup"

say() { echo "[backup $(date -u +%H:%M:%SZ)] $*"; }
nap() { sleep "$1" & wait $!; }
# Runs a script in its own process group, so that stopping the service ends pg_dump and pg_restore as well.
child=""
run() { local rc=0; setsid "$@" & child=$!; wait "$child" || rc=$?; child=""; return "$rc"; }
# What a run leaves half done: partial backup, work directory, database of the test restore.
clean() {
  rm -rf "${DIR:?}/.work"
  find "$DIR" -mindepth 1 -maxdepth 1 -type d -name '*.neu' -exec rm -rf {} + 2> /dev/null
  PGCONNECT_TIMEOUT=5 lh_sql postgres "DROP DATABASE IF EXISTS $SCRATCH WITH (FORCE)" > /dev/null 2>&1
}
stop() {
  trap '' TERM INT
  if [ -n "$child" ]; then say "stopped while a backup was running, cleaning up"; kill -KILL -- "-$child" 2> /dev/null; clean; report "running_since = NULL"; fi
  exit 0
}
trap stop TERM INT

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
  list "$1" | head -n "-$2" | while IFS= read -r old; do rm -rf "${DIR:?}/$old" "${DIR:?}/$old.without"; say "removed: $old"; done
}
# Stored settings. A database from before the columns keeps the environment.
load_settings() {
  local hours keep one
  read -r hours keep one <<< "$(lh_sql "$DB_NAME" "SELECT coalesce(interval_hours, 0), coalesce(keep_local, 0), (repository_confirmed_at IS NOT NULL AND target <> 'none')::int FROM backup_settings" 2>/dev/null | tr '|' ' ')"
  [ -n "${one:-}" ] || return 0
  ONE="$one"
  [ "${BACKUP_USE_SETTINGS:-0}" = 1 ] || return 0
  INTERVAL=$(( ${BACKUP_INTERVAL_HOURS:-24} * 3600 )); KEEP="${BACKUP_KEEP:-14}"
  [ "$hours" = 0 ] || INTERVAL=$(( hours * 3600 ))
  [ "$keep" = 0 ] || KEEP="$keep"
}
# The clock of this server (and of the database) is not behind the newest backup. Five minutes of difference are normal.
clock_ok() {
  local newest; newest="$(list "$STAMP" | tail -n 1)"
  [ -z "$newest" ] || [ "$(stat -c %Y "$DIR/$newest")" -le $(( $(date +%s) + 300 )) ] || return 1
  [ "$(lh_sql "$DB_NAME" "SELECT last_success_at > now() + interval '5 minutes' FROM backup_status" 2>/dev/null)" != t ]
}
remove() { rm -rf "${DIR:?}/$1" "${DIR:?}/$1.without"; say "removed: $1${2:+ ($2)}"; }
# With a repository: once a copy has arrived, only the newest backup stays, and beside it the last copied one while the newest
# is not copied yet. Before the first copy the configured number stays. Never while a copy runs.
tidy() {
  if [ "$ONE" != 1 ]; then prune "$STAMP" "$KEEP"; return; fi
  [ "${BACKUP_USE_SETTINGS:-0}" = 1 ] && clock_ok || return 0
  local state copied busy newest
  state="$(lh_sql "$DB_NAME" "SELECT coalesce(upload_running_since > now() - interval '2 minutes', false)::int, coalesce(CASE WHEN upload_revision = s.revision THEN upload_name END, '-') FROM backup_status, backup_settings s" 2>/dev/null | tr '|' ' ')"
  read -r busy copied <<< "$state"
  [ "${busy:-1}" = 0 ] || return 0
  # Without any copy for this target the number on the server stays bounded as before.
  if [ "$copied" = - ]; then prune "$STAMP" "$KEEP"; return; fi
  newest="$(list "$STAMP" | tail -n 1)"
  list "$STAMP" | while IFS= read -r old; do
    [ "$old" = "$newest" ] || [ "$old" = "$copied" ] || remove "$old"
  done
}
# Before the next backup: asks backup-upload whether the newest one is at the target (it copies it first, if needed), and only
# then removes what is on the server.
release() {
  [ "$ONE" = 1 ] && [ "${BACKUP_USE_SETTINGS:-0}" = 1 ] || return 0
  local newest left="$RELEASE_WAIT"
  newest="$(list "$STAMP" | tail -n 1)"
  [ -n "$newest" ] || return 0
  report "release_requested_at = now()" || return 0
  while [ "$(lh_sql "$DB_NAME" "SELECT released_at >= release_requested_at AND latest_name = '$newest' FROM backup_status" 2>/dev/null)" != t ]; do
    if [ "$left" -le 0 ]; then say "no answer from the target, $newest stays on the server"; return 0; fi
    nap 2; left=$(( left - 2 ))
  done
  list "$STAMP" | while IFS= read -r old; do remove "$old" "its copy is at the target"; done
}
# Best effort: a database without the table (older image) does not stop backups.
report() { lh_sql "$DB_NAME" "UPDATE backup_status SET $1" > /dev/null 2>&1; }
# Name of a checked backup and what it was saved without (kept in <name>.without next to it, for restarts).
report_latest() {
  local without=""
  [ ! -f "$DIR/$1.without" ] || without="$(tr -cd 'a-z,' < "$DIR/$1.without")"
  report "latest_name = '$1', latest_excluded = '$without'"
}
# After a restart or a restored database: the newest checked backup on disk counts.
report_newest() {
  local newest; newest="$(list "$STAMP" | tail -n 1)"
  [ -n "$newest" ] || return 0
  report "last_success_at = greatest(coalesce(last_success_at, '-infinity'), to_timestamp($(stat -c %Y "$DIR/$newest")))" || return 1
  report_latest "$newest" || say "note: backup name not recorded in the database"
}
# Parts the operator switched off (csv of files, invoice, dms). Empty without the table or for jobs.
excluded() {
  [ "${BACKUP_USE_SETTINGS:-0}" = 1 ] || return 0
  lh_sql "$DB_NAME" "SELECT excluded FROM backup_settings" 2>/dev/null | tr -cd 'a-z,'
}
requested() { [ "$(lh_sql "$DB_NAME" "SELECT requested_at IS NOT NULL FROM backup_status" 2>/dev/null)" = t ]; }
# The last run failed or was refused: it is made up for even if none is due yet. Success clears `failure`.
owed() { [ "$(lh_sql "$DB_NAME" "SELECT failure IS NOT NULL FROM backup_status" 2>/dev/null)" = t ]; }
# Sleeps up to $1 seconds, ending early when the app asks for a backup.
pause() {
  local left="$1"
  while [ "$left" -gt 0 ]; do
    nap 5; left=$(( left - 5 ))
    ! requested || return 0
  done
}
# In one step with the end of the run, so the app never shows a refused backup as running.
failed() { # backup|verify|space|clock
  if [ "$1" = space ] && report "running_since = NULL, last_failure_at = now(), failure = 'space', space_low = false, $(space_columns)"; then return; fi
  # A database from before the space columns still learns that the backup failed.
  report "running_since = NULL, last_failure_at = now(), failure = '$([ "$1" = space ] && echo backup || echo "$1")'" || say "Hinweis: Stand nicht in der Datenbank vermerkt"
}
space_columns() { echo "space_free_bytes = $LH_FREE_KB * 1024::bigint, space_needed_bytes = $LH_NEED_KB * 1024::bigint, space_place = nullif('$LH_PLACE', '')"; }
# What a run takes at most, in KB: at the target the dump and the files, and the files once more for the test restore; on the
# disk of the database the test restore. Sets TARGET_KB, COPY_KB (what stays at the target) and LH_DB_KB.
run_needs() { # WITHOUT
  local files=0
  LH_DB_KB="$(lh_db_kb "$DB_NAME" "$1" 2> /dev/null)" || return 1
  if [ -n "${OBJECT_STORE_FS_PATH:-}" ] && [[ ",$1," != *,files,* ]]; then files="$(lh_du_kb "$OBJECT_STORE_FS_PATH")"; fi
  df -Pk "$DIR" > /dev/null 2>&1 || return 1
  # A dump for the repository is not compressed (restic finds the unchanged parts): files stored in the database are hex text.
  local factor=6; [ "$ONE" != 1 ] || factor=10
  COPY_KB=$(( ${LH_DB_KB% *} * factor / 5 + files )); TARGET_KB=$(( COPY_KB + files )); export LH_DB_KB
}
room() { lh_space "$DIR" "$TARGET_KB" $(( ${LH_DB_KB% *} + ${LH_DB_KB#* } )) "$@"; }
# Early warning, before a run is refused: is there room for the next backup and one more (once the old ones are removed again:
# a quarter on top) and for a database that has grown by a quarter?
measure() {
  local margin low=false
  run_needs "$(excluded)" || return 1
  margin="$COPY_KB"; [ "$ONE" = 1 ] || [ "$(list "$STAMP" | wc -l)" -lt "$KEEP" ] || margin=$(( TARGET_KB / 4 ))
  [ "$ONE" != 1 ] || margin=$(( TARGET_KB / 4 )) # room for a second one, for when the target does not answer
  room "$margin" $(( ${LH_DB_KB% *} / 4 )) || low=true
  report "space_low = $low, $(space_columns)" || true # database from before the columns
}
run_once() {
  local name out without rc=0
  report "requested_at = NULL, running_since = now()"
  without="$(excluded)"
  clean
  if ! clock_ok; then say "ERROR: the clock is behind the newest backup, nothing is written or removed"; failed clock; return 1; fi
  if [ "$ONE" = 1 ]; then release; else prune "$STAMP" "$KEEP"; fi
  if ! run_needs "$without"; then say "FEHLER: Größe der Datenbank oder Ziel nicht lesbar"; failed backup; return 1; fi
  if ! room; then lh_no_space; failed space; return 1; fi
  name="$(date -u +%Y-%m-%d_%H%M%S)"
  while [ -e "$DIR/$name" ]; do sleep 1; name="$(date -u +%Y-%m-%d_%H%M%S)"; done
  out="$DIR/$name.neu"
  mkdir -p "$DIR/.work"
  run env LH_DUMP_UNCOMPRESSED="$ONE" bash "$HERE/backup.sh" --out "$out" ${without:+--without "$without"} || rc=$?
  if [ "$rc" != 0 ]; then
    [ "$rc" != "$LH_NO_SPACE" ] || room
    clean
    if [ "$rc" = "$LH_NO_SPACE" ]; then failed space; else say "ERROR: backup failed"; failed backup; fi
    return 1
  fi
  run env TMPDIR="$DIR/.work" bash "$HERE/restore.sh" "$out" --verify-only --scratch-db "$SCRATCH" || rc=$?
  if [ "$rc" = "$LH_NO_SPACE" ]; then
    room; clean; failed space # filled up while the dump was written
    return 1
  elif [ "$rc" != 0 ]; then
    mv "$out" "$DIR/$name.ungeprueft"; prune "$STAMP\\.ungeprueft" 1
    clean
    say "FEHLER: Test-Restore fehlgeschlagen, $name.ungeprueft zählt nicht als Sicherung"
    failed verify
    return 1
  fi
  mv "$out" "$DIR/$name"
  clean
  [ -z "$without" ] || printf '%s\n' "$without" > "$DIR/$name.without"
  say "Sicherung geprüft: $name"
  report "running_since = NULL, last_success_at = now(), failure = NULL" || say "Hinweis: Stand nicht in der Datenbank vermerkt"
  report_latest "$name"
  tidy
}

lh_db_init
mkdir -p "$DIR" && chmod 700 "$DIR"
load_settings
if [ "${BACKUP_SPACE_ONLY:-0}" = 1 ]; then
  run_needs "" || lh_die "Größe der Datenbank nicht lesbar"
  room || { lh_no_space; exit "$LH_NO_SPACE"; }
  say "Platz reicht: $(lh_size "$LH_FREE_KB") frei, $(lh_size "$LH_NEED_KB") nötig"; exit 0
fi
say "Ziel $DIR, alle $(( INTERVAL / 3600 )) h, behält $KEEP geprüfte Sicherungen"
waiting=0
reported=0
cleaned=0
measured=""
# A run killed half way must not show as running for ever.
[ "${BACKUP_ONCE:-0}" = 1 ] || report "running_since = NULL"
while :; do
  [ "$reported" = 1 ] || ! report_newest || reported=1
  [ "$cleaned" = 1 ] || ! clean || cleaned=1
  load_settings
  if due || requested || owed; then
    if database_has_tables; then
      waiting=0
      ok=0; run_once || ok=1
      measured=""
      report "running_since = NULL"
      if [ "$ok" != 0 ]; then
        [ "${BACKUP_ONCE:-0}" != 1 ] || exit 1
        say "next attempt in $(( RETRY_SECONDS / 60 )) minutes"; pause "$RETRY_SECONDS"; continue
      fi
    else
      [ "$waiting" = 1 ] || say "Datenbank nicht erreichbar oder noch leer, warte"
      waiting=1
    fi
  fi
  [ "$ONE" != 1 ] || tidy # the copy may have arrived since the last run
  if [ -z "$measured" ] || [ $(( SECONDS - measured )) -ge 3600 ]; then ! measure || measured="$SECONDS"; fi
  [ "${BACKUP_ONCE:-0}" != 1 ] || exit 0
  pause 60
done
