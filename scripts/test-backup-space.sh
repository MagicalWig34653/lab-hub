#!/usr/bin/env bash
# Card 7DBE565C: the backup service on file systems that are too small, against a real PostgreSQL. Too little space at the
# target or on the disk of the database: the run is refused, the live database stays writable, the reason is in backup_status;
# with space again it continues by itself. A stopped or killed run leaves nothing behind. restore.sh and backup.sh refuse too.
# Creates its own containers, volumes (tmpfs of fixed size) and network and removes only those.
# Usage: scripts/test-backup-space.sh   (PG_MAJOR=17)      LH_SCRIPTS=DIR tests another state of deploy/ (red proof).
# shellcheck disable=SC2015  # ok/bad always return 0
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPTS="${LH_SCRIPTS:-$ROOT/deploy}"
PG="postgres:${PG_MAJOR:-17}"
ID="lhsp$$"
fails=0
ok() { echo "ok   $*"; }
bad() { echo "FEHL $*"; fails=1; }
mkdir -p "$HOME/.cache"
W="$(mktemp -d "$HOME/.cache/labhub-space.XXXXXX")" # Colima mounts only HOME
cleanup() {
  docker rm -f -v "$ID-service" "$ID-db" >/dev/null 2>&1 || true
  docker volume rm "$ID-target" "$ID-data" >/dev/null 2>&1 || true
  docker network rm "$ID" >/dev/null 2>&1 || true
  rm -rf "$W"
}
trap cleanup EXIT
mkdir -p "$W/lh/swarm"
cp "$SCRIPTS/backup.sh" "$SCRIPTS/restore.sh" "$SCRIPTS/backup-common.sh" "$SCRIPTS/swarm/backup-service.sh" "$W/lh/"
cp "$SCRIPTS/swarm/secrets.sh" "$W/lh/swarm/"

small() { docker volume create --driver local --opt type=tmpfs --opt device=tmpfs --opt "o=size=$2" "$1" >/dev/null; }
docker network create "$ID" >/dev/null
small "$ID-data" 600m
small "$ID-target" 400m
# The target is mounted here as well, so the tmpfs keeps its content between the runs of the service.
docker run -d --name "$ID-db" --network "$ID" --network-alias db -v "$ID-data:/var/lib/postgresql/data" -v "$ID-target:/backups" \
  -e POSTGRES_USER=labhub -e POSTGRES_PASSWORD=test-only -e POSTGRES_DB=labhub "$PG" >/dev/null
q() { docker exec "$ID-db" psql -U labhub -d labhub -X -Atq -v ON_ERROR_STOP=1 -c "$1"; }
in_db() { docker exec "$ID-db" bash -c "$1"; }
for _ in $(seq 1 60); do docker exec "$ID-db" pg_isready -h 127.0.0.1 -U labhub >/dev/null 2>&1 && break; sleep 1; done

RESERVE=40
lh() { # docker arguments and command
  docker run --network "$ID" --read-only --tmpfs /tmp -v "$W/lh:/lh:ro" -v "$ID-target:/backups" \
    -e DB_HOST=db -e DB_NAME=labhub -e DB_USER=labhub -e DB_PASSWORD=test-only -e LH_SPACE_RESERVE_MB="$RESERVE" "$@"
}
once() { lh --rm -e BACKUP_ONCE=1 -e BACKUP_INTERVAL_HOURS="${HOURS:-0}" -e BACKUP_KEEP="${KEEP:-1}" "$PG" bash /lh/backup-service.sh; }
start() { lh -d --name "$ID-service" -e BACKUP_KEEP=1 -e BACKUP_RETRY_SECONDS=5 "$@" "$PG" bash /lh/backup-service.sh >/dev/null; }
drop_service() { docker rm -f -v "$ID-service" >/dev/null; }
fill() { in_db "dd if=/dev/zero of=$1/ballast bs=1M count=$2 status=none" || true; }
free_mb() { in_db "df -Pm $1 | awk 'NR == 2 { print \$4 }'"; }
# Leaves $2 MB free on the file system $1.
leave() { fill "$1" $(( $(free_mb "$1") - $2 )); }
verified() { in_db 'ls -1 /backups | grep -cE "^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$" || true'; }
leftovers() { in_db 'ls -d /backups/*.neu /backups/.work /backups/*.ungeprueft 2>/dev/null || true'; q "select datname from pg_database where datname like '%_verify%'"; }
clean_state() { [ -z "$(leftovers)" ] && ok "$1: no scratch database, no .neu, no .work" || bad "$1: left over: $(leftovers | tr '\n' ' ')"; }
status() { q "select coalesce(failure, '-') || ' ' || coalesce(space_place, '-') || ' ' || (space_needed_bytes > space_free_bytes)::text || ' ' || space_low::text from backup_status" 2>&1; }
writable() { q "insert into beleg(text) values ('after')" >/dev/null 2>&1 && ok "$1: the live database is still writable" || bad "$1: the live database is not writable: $(q 'select 1' 2>&1 | head -n 1)"; }
wait_for() { local i; for ((i = 0; i < 60; i++)); do [ "$(eval "$1")" != "$2" ] || return 0; sleep 1; done; return 1; }

table() { sed -n "/CREATE TABLE $1/,/\"\"\"/p" "$ROOT/backend/Sources/HubCore/System/BackupStatus.swift" | sed '$d'; }
q "$(table backup_status); INSERT INTO backup_status DEFAULT VALUES"
q "$(sed -n '/--settings-begin/,/--settings-end/{p;/--settings-end/q;}' "$ROOT/backend/Sources/HubCore/System/BackupSettings.swift")"
q "$(sed -n '/--space-begin/,/--space-end/{p;/--space-end/q;}' "$ROOT/backend/Sources/HubCore/System/BackupSpace.swift")"
# About 60 MB of files that do not compress, stored in the database as with OBJECT_STORE=db.
q "create table beleg(id serial primary key, text text); create table object_chunks(id int, data bytea);
   create extension pgcrypto; insert into object_chunks select g, (select string_agg(gen_random_bytes(1000), '') from generate_series(1, 1000) where g > 0) from generate_series(1, 60) g"
q "alter system set max_wal_size = '64MB'" >/dev/null; q "select pg_reload_conf(); checkpoint" >/dev/null

echo "== disk of the database too small"
leave /var/lib/postgresql/data 100
if out="$(once 2>&1)"; then bad "run was not refused"; else ok "run refused"; fi
grep -q 'Zu wenig Platz auf der Platte der Datenbank: .* frei, .* nötig, es fehlen' <<< "$out" && ok "the log names free, needed and missing space" || { bad "log"; tail -n 5 <<< "$out"; }
grep -q 'pg_dump' <<< "$out" && bad "the dump was started all the same" || ok "nothing was started"
writable "database disk"
clean_state "database disk"
[ "$(status)" = "space database true false" ] && ok "reason in backup_status" || bad "status: $(status)"
[ "$(verified)" = 0 ] && ok "no backup counted" || bad "a backup was counted"

echo "== with space again the running service continues by itself"
start
wait_for "docker logs $ID-service 2>&1 | grep -c 'next attempt'" 0 || true
wait_for "status" "space database true false" || bad "service: $(status)"
in_db 'rm -f /var/lib/postgresql/data/ballast'
wait_for verified 1 && ok "backup made without any action" || { bad "no backup after space was freed"; docker logs --tail 15 "$ID-service"; }
wait_for "q \"select coalesce(failure, '-') from backup_status\"" - && ok "reason cleared" || bad "status: $(status)"
drop_service; clean_state "after the backup"

echo "== target too small"
leave /backups 90
if out="$(once 2>&1)"; then bad "run was not refused (target)"; else ok "run refused"; fi
grep -q 'Zu wenig Platz am Ziel' <<< "$out" && ok "the log names the target" || { bad "log (target)"; tail -n 5 <<< "$out"; }
[ "$(status)" = "space target true false" ] && ok "reason in backup_status" || bad "status: $(status)"
[ "$(verified)" = 1 ] && ok "the good backup is still there" || bad "good backup gone"
clean_state "target"; writable "target"
in_db 'rm -f /backups/ballast'

echo "== start from the app"
leave /backups 90
q "update backup_status set requested_at = now(), failure = null, last_success_at = now()"
if HOURS=24 once >/dev/null 2>&1; then bad "request was not refused"; else ok "a backup asked for in the app is refused as well"; fi
[ "$(status)" = "space target true false" ] && [ "$(q 'select requested_at is null from backup_status')" = t ] && ok "the request is answered with the reason" || bad "status: $(status)"
in_db 'rm -f /backups/ballast'
# None is due (the last good one is new), but the one asked for is still owed, also after a restart of the service.
HOURS=24 once >/dev/null 2>&1 || true
[ "$(status | cut -d ' ' -f 1)" = - ] && ok "with space again the refused request is made up for" || bad "refused request forgotten: $(status)"

echo "== early warning"
once >/dev/null 2>&1 && [ "$(status | awk '{ print $1, $4 }')" = "- false" ] && ok "enough space: no warning" || bad "status: $(status)"
in_db 'rm -f /backups/ballast'; leave /backups 135
HOURS=24 once >/dev/null 2>&1 || bad "measuring run"
[ "$(status)" = "- target true true" ] && ok "getting tight: warned before a run is refused" || bad "status: $(status)"
in_db 'rm -f /backups/ballast'

echo "== files left out count less"
leave /backups 90
q "update backup_settings set excluded = 'files'"
HOURS=0 lh --rm -e BACKUP_ONCE=1 -e BACKUP_INTERVAL_HOURS=0 -e BACKUP_KEEP=9 -e BACKUP_USE_SETTINGS=1 "$PG" bash /lh/backup-service.sh >/dev/null 2>&1 \
  && ok "without the files there is room" || bad "refused although the files are left out: $(status)"
q "update backup_settings set excluded = ''"; in_db 'rm -f /backups/ballast'

echo "== restore.sh and backup.sh"
name="$(in_db 'for d in /backups/2*; do [ -s "$d/db.dump" ] && [ "$(stat -c %s "$d/db.dump")" -gt 30000000 ] && basename "$d"; done | tail -n 1')"
real="$(q "select pg_database_size('labhub') / 1024")"
estimate="$(lh --rm "$PG" bash -c ". /lh/backup-common.sh; lh_db_init; lh_dump_kb /backups/$name/db.dump" 2>/dev/null || echo 0)"
[ "$estimate" -ge $(( real * 9 / 10 )) ] && [ "$estimate" -le $(( real * 2 )) ] && ok "size from the dump: $estimate KB, database $real KB" || bad "size from the dump: $estimate KB, database $real KB"
q "create database ziel" >/dev/null
leave /var/lib/postgresql/data 100
for args in "--verify-only" "--db ziel" "--space-only"; do
  rc=0; out="$(lh --rm "$PG" bash /lh/restore.sh "/backups/$name" $args 2>&1)" || rc=$?
  [ "$rc" = 28 ] && grep -q 'Zu wenig Platz auf der Platte der Datenbank' <<< "$out" && ok "restore.sh $args refused (exit 28)" || { bad "restore.sh $args: exit $rc"; tail -n 3 <<< "$out"; }
done
writable "restore.sh"; clean_state "restore.sh"
in_db 'rm -f /var/lib/postgresql/data/ballast'
lh --rm "$PG" bash /lh/restore.sh "/backups/$name" --db ziel >/dev/null 2>&1 && ok "restore.sh --db runs with space" || bad "restore.sh --db with space"
q "drop database ziel" >/dev/null
leave /backups 60; rc=0
lh --rm "$PG" bash /lh/backup.sh --out /backups/by-hand >/dev/null 2>&1 || rc=$?
[ "$rc" = 28 ] && [ -z "$(in_db 'ls -d /backups/by-hand 2>/dev/null || true')" ] && ok "backup.sh refused (exit 28), nothing left" || bad "backup.sh: exit $rc"
in_db 'rm -rf /backups/ballast /backups/by-hand'

echo "== a stopped or killed run"
running() { in_db 'ls -d /backups/*.neu 2>/dev/null | wc -l'; }
start -e BACKUP_INTERVAL_HOURS=0
wait_for running 1 || bad "no run to stop"
docker stop -t 30 "$ID-service" >/dev/null; clean_state "stopped"
drop_service
start -e BACKUP_INTERVAL_HOURS=0
wait_for running 1 || bad "no run to kill"
docker kill "$ID-service" >/dev/null; [ -n "$(leftovers)" ] || bad "nothing left to clean, the test proves nothing"
drop_service
HOURS=24 once >/dev/null 2>&1 || true
clean_state "killed, then started without a run being due"

[ "$fails" = 0 ] && echo "test-backup-space: ok" || echo "test-backup-space: Fehler"
exit "$fails"
