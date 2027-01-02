#!/usr/bin/env bash
# E2E test of the backup service (deploy/swarm/backup-service.sh) against a real PostgreSQL: schedule, test restore,
# retention, failed test restore. Creates its own containers and network and removes only those.
# Usage: scripts/test-backup-service.sh   (PG_MAJOR=17)
# shellcheck disable=SC2015  # ok/bad always return 0
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PG="postgres:${PG_MAJOR:-17}"
ID="lhbk$$"
fails=0
ok() { echo "ok   $*"; }
bad() { echo "FEHL $*"; fails=1; }
cleanup() { docker rm -f -v "$ID-db" >/dev/null 2>&1 || true; docker volume rm "$ID-target" "$ID-objects" >/dev/null 2>&1 || true; docker network rm "$ID" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker network create "$ID" >/dev/null
docker volume create "$ID-target" >/dev/null
docker volume create "$ID-objects" >/dev/null
docker run -d --name "$ID-db" --network "$ID" --network-alias db -e POSTGRES_USER=labhub -e POSTGRES_PASSWORD=test-only -e POSTGRES_DB=labhub "$PG" >/dev/null
psql_db() { docker exec "$ID-db" psql -U "${2:-labhub}" -d labhub -X -Atq -v ON_ERROR_STOP=1 -c "$1"; }
for _ in $(seq 1 60); do docker exec "$ID-db" pg_isready -h 127.0.0.1 -U labhub >/dev/null 2>&1 && break; sleep 1; done

# The service exactly as in the stack: same files at the same paths (deploy/swarm/stack.backup.yaml), one cycle.
service() { # extra docker args...
  docker run --rm --network "$ID" --read-only --tmpfs /tmp \
    -v "$ROOT/deploy/backup.sh:/lh/backup.sh:ro" -v "$ROOT/deploy/restore.sh:/lh/restore.sh:ro" \
    -v "$ROOT/deploy/backup-common.sh:/lh/backup-common.sh:ro" -v "$ROOT/deploy/swarm/secrets.sh:/lh/swarm/secrets.sh:ro" \
    -v "$ROOT/deploy/swarm/backup-service.sh:/lh/backup-service.sh:ro" \
    -v "${TARGET_MOUNT:-$ID-target:/backups}" -v "$ID-objects:/objects" \
    -e DB_HOST=db -e DB_PORT=5432 -e DB_NAME=labhub -e DB_USER=labhub -e DB_PASSWORD=test-only \
    -e BACKUP_ONCE=1 -e BACKUP_INTERVAL_HOURS=24 -e BACKUP_KEEP=2 "$@" "$PG" bash /lh/backup-service.sh
}
in_target() { docker run --rm -v "$ID-target:/backups" "$PG" bash -c "$1"; }
# Names of verified backups (exactly <date>_<time>), oldest first.
verified() { in_target 'cd /backups && ls -1 | grep -E "^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$" | sort' || true; }
age() { in_target 'for d in /backups/*_*; do t=$(stat -c %Y "$d"); touch -d "@$((t - 90000))" "$d"; done'; sleep 1; }

out="$(service 2>&1)" && ok "empty database: service waits instead of failing" || { bad "empty database"; echo "$out"; }
[ -z "$(verified)" ] && ok "no backup of an empty database" || bad "backup of an empty database"

# The status table the service reports into (migration 0xx_backup_status in the backend).
psql_db "$(sed -n '/CREATE TABLE backup_status/,/"""/p' "$ROOT/backend/Sources/HubCore/System/BackupStatus.swift" | sed '$d'); INSERT INTO backup_status DEFAULT VALUES"
# Card 2EB68EE8 (review 18.12.): content selection, start from the app, name of the latest checked backup.
psql_db "$(sed -n '/--settings-begin/,/--settings-end/{p;/--settings-end/q;}' "$ROOT/backend/Sources/HubCore/System/BackupSettings.swift")"
status() { psql_db "select coalesce(failure, '-') || ' ' || (last_success_at is not null) || ' ' || (coalesce(last_failure_at, '-infinity') > coalesce(last_success_at, '-infinity')) from backup_status"; }

psql_db "create table beleg(id int primary key, text text); insert into beleg select g, 'zeile ' || g from generate_series(1, 500) g"
docker run --rm -v "$ID-objects:/objects" "$PG" bash -c 'mkdir -p /objects/ab && echo datei > /objects/ab/eins' >/dev/null

out="$(service -e OBJECT_STORE_FS_PATH=/objects 2>&1)" && ok "first run succeeds" || { bad "first run"; echo "$out"; }
first="$(verified)"
[ "$(wc -w <<< "$first" | tr -d ' ')" = 1 ] && ok "one verified backup: $first" || { bad "backups: $first"; echo "$out"; }
grep -q 'VERIFY OK' <<< "$out" && ok "test restore ran" || bad "no test restore in the log"
[ "$(status)" = "- true false" ] && ok "status in the database: successful backup" || bad "status after success: $(status)"
in_target "test -s /backups/$first/db.dump && cat /backups/$first/objects/ab/eins" | grep -qx datei && ok "database dump and files are in the backup" || bad "backup content"
[ "$(psql_db "select count(*) from pg_database where datname like 'labhub_verify%'")" = 0 ] && ok "scratch database removed" || bad "scratch database left over"

out="$(service -e OBJECT_STORE_FS_PATH=/objects 2>&1)" && [ "$(verified)" = "$first" ] && ok "not due: nothing new" || { bad "second run within the interval"; echo "$out"; }

in_target 'mkdir -p /backups/fremd && echo x > /backups/fremd/datei'
for _ in 1 2; do age; out="$(service 2>&1)" || { bad "due run"; echo "$out"; }; done
now="$(verified)"
[ "$(wc -w <<< "$now" | tr -d ' ')" = 2 ] && ! grep -qx "$first" <<< "$now" && ok "retention keeps the newest 2" || bad "retention: $now"
in_target 'test -f /backups/fremd/datei' && ok "foreign directory untouched" || bad "foreign directory removed"

# Start from the app: a request runs a backup although none is due; the service clears it and names the backup.
psql_db "create table invoice_probe(id int primary key); insert into invoice_probe values (1); create table dms_probe(id int primary key references invoice_probe); insert into dms_probe values (1); delete from dms_probe; create table dms_solo(id int); insert into dms_solo values (7)"
psql_db "update backup_status set requested_at = now()"
sleep 1
before="$(verified | tail -n 1)"
out="$(service -e OBJECT_STORE_FS_PATH=/objects -e BACKUP_USE_SETTINGS=1 2>&1)" || { bad "requested run"; echo "$out"; }
latest="$(verified | tail -n 1)"
[ "$latest" != "$before" ] && ok "a request starts a backup that is not due" || { bad "request ignored"; echo "$out"; }
[ "$(psql_db "select (requested_at is null)::text || ' ' || (running_since is null)::text || ' ' || latest_name || ' [' || latest_excluded || ']' from backup_status")" = "true true $latest []" ] \
  && ok "request cleared, latest backup named" || bad "status after request: $(psql_db 'select * from backup_status')"

# Content selection: files and one module left out; the others stay. Restore keeps the tables, without the excluded rows.
contents() { in_target "cd /backups/$1 && ls; [ ! -d objects ] || echo HAS_OBJECTS"; }
table_data() { docker run --rm -v "$ID-target:/backups:ro" "$PG" pg_restore --list "/backups/$1/db.dump" | grep -c "TABLE DATA public $2 " || true; }
psql_db "update backup_settings set excluded = 'dms,files'; update backup_status set requested_at = now()"
sleep 1
out="$(service -e OBJECT_STORE_FS_PATH=/objects -e BACKUP_USE_SETTINGS=1 2>&1)" || { bad "run with selection"; echo "$out"; }
part="$(verified | tail -n 1)"
[ "$(table_data "$part" dms_solo)" = 0 ] && [ "$(table_data "$part" invoice_probe)" = 1 ] && [ "$(table_data "$part" beleg)" = 1 ] \
  && ok "documents left out, invoices and base data stay" || { bad "selection: dms=$(table_data "$part" dms_solo) invoice=$(table_data "$part" invoice_probe)"; echo "$out"; }
grep -q HAS_OBJECTS <<< "$(contents "$part")" && bad "files were copied although left out" || ok "files left out"
[ "$(psql_db "select latest_excluded from backup_status")" = "dms,files" ] && ok "status names what is missing" || bad "latest_excluded"
grep -q 'VERIFY OK' <<< "$out" && ok "partial backup passes the test restore" || bad "partial backup not verified"

# Files in the database (OBJECT_STORE=db): leaving files out drops the rows of object_chunks, keeps the table.
psql_db "create table object_chunks(id int); insert into object_chunks values (1); update backup_settings set excluded = 'files'; update backup_status set requested_at = now()"
sleep 1
out="$(service -e BACKUP_USE_SETTINGS=1 2>&1)" || { bad "run without database files"; echo "$out"; }
part="$(verified | tail -n 1)"
[ "$(table_data "$part" object_chunks)" = 0 ] && [ "$(table_data "$part" dms_solo)" = 1 ] && ok "files stored in the database left out" || bad "object_chunks: $(table_data "$part" object_chunks)"

# Without BACKUP_USE_SETTINGS (backup before an upgrade or node move) everything is always included.
age
out="$(service -e OBJECT_STORE_FS_PATH=/objects 2>&1)" || { bad "full run"; echo "$out"; }
full="$(verified | tail -n 1)"
[ "$(table_data "$full" dms_solo)" = 1 ] && [ "$(table_data "$full" object_chunks)" = 1 ] && grep -q HAS_OBJECTS <<< "$(contents "$full")" \
  && ok "backup before upgrade or move is always complete" || bad "upgrade backup incomplete"
psql_db "update backup_settings set excluded = ''; drop table object_chunks, dms_solo, dms_probe, invoice_probe"
now="$(verified)"

# A test restore that fails (role without CREATEDB) must not count as a backup and must not push out good ones.
psql_db "create role nurlesen login password 'test-only'; grant pg_read_all_data to nurlesen; grant update on backup_status to nurlesen"
age
if out="$(service -e DB_USER=nurlesen 2>&1)"; then bad "failed test restore reported as success"; echo "$out"; else ok "failed test restore: exit code not 0"; fi
grep -q 'FEHLER' <<< "$out" && ok "failure is in the log" || bad "no FEHLER line"
[ "$(status)" = "verify true true" ] && ok "status in the database: failed test restore" || bad "status after failed verify: $(status)"
[ "$(verified)" = "$now" ] && ok "good backups kept, the unverified one does not count" || bad "after failure: $(verified)"
[ "$(in_target 'ls -d /backups/*.ungeprueft 2>/dev/null | wc -l' | tr -d ' ')" = 1 ] && ok "unverified backup kept for inspection" || bad "unverified backup missing"

# A dump that cannot be written (full or read-only target) is reported as well; the next good run clears it.
psql_db "update backup_status set last_success_at = now() - interval '3 days', last_failure_at = null, failure = null"
age
if out="$(TARGET_MOUNT="$ID-target:/backups:ro" service 2>&1)"; then bad "unwritable target reported as success"; else ok "unwritable target: exit code not 0"; fi
[ "$(status)" = "backup true true" ] && ok "status in the database: failed backup" || { bad "status after failed backup: $(status)"; echo "$out"; }
age
out="$(service 2>&1)" || { bad "run after failure"; echo "$out"; }
[ "$(status)" = "- true false" ] && ok "the next good backup clears the failure" || bad "status after recovery: $(status)"
# After a restart (or a restored database) the newest checked backup on disk counts, also when none is due.
psql_db "update backup_status set last_success_at = null"
out="$(service 2>&1)" || { bad "restart"; echo "$out"; }
[ "$(status)" = "- true false" ] && ok "restart reports the newest backup on disk" || bad "status after restart: $(status)"
# Card 79785115: stored interval and count, and with a repository exactly one backup on the server. The uploader is played by SQL.
psql_db "$(sed -n '/--space-begin/,/--space-end/{p;/--space-end/q;}' "$ROOT/backend/Sources/HubCore/System/BackupSpace.swift")"
psql_db "$(sed -n '/--repository-begin/,/--repository-end/{p;/--repository-end/q;}' "$ROOT/backend/Sources/HubCore/System/BackupRepository.swift")"
app() { service -e BACKUP_USE_SETTINGS=1 -e BACKUP_KEEP=14 -e BACKUP_RELEASE_WAIT=15 "$@"; }
count() { verified | grep -c . || true; }
newest() { verified | tail -n 1; }
# The uploader has copied the newest backup and is not busy.
copied() { psql_db "update backup_status set upload_name = latest_name, upload_revision = (select revision from backup_settings), upload_running_since = null"; }
# A backup that is due again, without waiting.
again() { psql_db "update backup_status set requested_at = now()"; sleep 1; }

psql_db "update backup_status set failure = null, last_failure_at = null, upload_name = null"
for _ in 1 2; do age; app >/dev/null 2>&1; done
psql_db "update backup_settings set interval_hours = 100"
before="$(newest)"; age; out="$(app 2>&1)" && [ "$(newest)" = "$before" ] && ok "the stored interval counts, not the environment (25 h old, every 100 h)" || { bad "stored interval"; echo "$out"; }
psql_db "update backup_settings set interval_hours = 1, keep_local = 3"
sleep 1; out="$(app 2>&1)" && [ "$(newest)" != "$before" ] && ok "a shorter stored interval applies at the next look" || { bad "shorter interval"; echo "$out"; }
[ "$(count)" = 3 ] && ok "without a repository the stored count applies: 3" || bad "stored count: $(verified)"

psql_db "update backup_settings set target = 'sftp', repository_secret = 'sealed', repository_confirmed_at = now(), keep_local = null, interval_hours = null; update backup_status set upload_name = null"
again; out="$(app 2>&1)" || { bad "run before the first copy"; echo "$out"; }
[ "$(count)" = 4 ] && ok "nothing removed before the first copy has arrived" || { bad "before the first copy: $(verified)"; echo "$out"; }
copied
out="$(app 2>&1)" || { bad "clean up"; echo "$out"; }
[ "$(count)" = 1 ] && [ "$(newest)" = "$(psql_db 'select latest_name from backup_status')" ] && ok "switch from many to one: only the copied one stays" || { bad "switch to one: $(verified)"; echo "$out"; }

psql_db "update backup_status set upload_name = null"
again; out="$(app -e BACKUP_KEEP=2 2>&1)" || { bad "run without a copy"; echo "$out"; }
again; out="$(app -e BACKUP_KEEP=2 2>&1)" || { bad "second run without a copy"; echo "$out"; }
[ "$(count)" = 2 ] && ok "no copy arrives: the backups on the server stay at the number kept" || { bad "without a copy: $(verified)"; echo "$out"; }
again; out="$(app 2>&1)" || { bad "run before the switch"; echo "$out"; }
copied
out="$(app 2>&1)" || { bad "clean up again"; echo "$out"; }

# Before the next backup the old one goes, but only with the answer that its copy is at the target.
old="$(newest)"; again
( for _ in $(seq 60); do psql_db "update backup_status set released_at = now() where release_requested_at > coalesce(released_at, '-infinity')" >/dev/null 2>&1; sleep 1; done ) &
uploader=$!
out="$(app 2>&1)" || { bad "run with answer"; echo "$out"; }
kill "$uploader" 2>/dev/null; wait "$uploader" 2>/dev/null || true
[ "$(count)" = 1 ] && [ "$(newest)" != "$old" ] && grep -q "removed: $old (its copy is at the target)" <<< "$out" \
  && [ "$(grep -n -m1 "removed: $old" <<< "$out" | cut -d: -f1)" -lt "$(grep -n -m1 'Sicherung geprüft' <<< "$out" | cut -d: -f1)" ] \
  && ok "old backup removed before the new one, one on the server" || { bad "release before the run: $(verified)"; echo "$out"; }

copied; old="$(newest)"; again
out="$(app 2>&1)" || { bad "target unreachable"; echo "$out"; }
[ "$(count)" = 2 ] && grep -qx "$old" <<< "$(verified)" && ok "no answer from the target: the old backup stays, the new one fits beside it" || { bad "unreachable: $(verified)"; echo "$out"; }
again; out="$(app 2>&1)" || { bad "target still unreachable"; echo "$out"; }
[ "$(count)" = 2 ] && grep -qx "$old" <<< "$(verified)" && ok "still unreachable: the copied one and the newest, not more" || { bad "unreachable twice: $(verified)"; echo "$out"; }

now="$(verified)"; again
if out="$(app -e LH_SPACE_RESERVE_MB=100000000 2>&1)"; then bad "run without space succeeded"; else ok "no room for a second one: nothing starts"; fi
[ "$(verified)" = "$now" ] && [ "$(psql_db 'select failure from backup_status')" = space ] && ok "old backups stay, red note 'space'" || { bad "space: $(verified)"; echo "$out"; }

# Jobs before an upgrade, a move or a restore never remove anything in this mode.
copied; now="$(verified)"; age
out="$(service -e BACKUP_KEEP=1 -e BACKUP_INTERVAL_HOURS=0 2>&1)" || { bad "job run"; echo "$out"; }
[ "$(count)" = $(( $(wc -w <<< "$now") + 1 )) ] && ok "a backup job removes nothing" || { bad "job: $(verified)"; echo "$out"; }

# A copy in progress is not pulled away.
psql_db "update backup_status set upload_running_since = now()"
now="$(verified)"
out="$(app 2>&1)" && [ "$(verified)" = "$now" ] && ok "nothing removed while a copy runs" || { bad "removed during a copy: $(verified)"; echo "$out"; }
copied
out="$(app 2>&1)" || { bad "clean up after the copy"; echo "$out"; }

# A clock that is behind the newest backup: neither back up nor remove.
in_target 'for d in /backups/*_*; do touch -d "+2 days" "$d"; done'
now="$(verified)"; again
if out="$(app 2>&1)"; then bad "run with a clock behind"; else ok "clock behind the newest backup: refused"; fi
[ "$(verified)" = "$now" ] && [ "$(psql_db 'select failure from backup_status')" = clock ] && ok "nothing removed, red note 'clock'" || { bad "clock: $(verified)"; echo "$out"; }
in_target 'for d in /backups/*_*; do touch "$d"; done'
psql_db "update backup_status set failure = null, last_failure_at = null, last_success_at = now()"
# A database without the table (older image): the service still backs up.
psql_db "drop table backup_status"
age
out="$(service 2>&1)" && grep -q 'Sicherung geprüft' <<< "$out" && ok "without the status table the backup still runs" || { bad "without status table"; echo "$out"; }

[ "$fails" = 0 ] && echo "test-backup-service: ok" || echo "test-backup-service: Fehler"
exit "$fails"
