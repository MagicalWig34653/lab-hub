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
    -v "$ID-target:/backups" -v "$ID-objects:/objects" \
    -e DB_HOST=db -e DB_PORT=5432 -e DB_NAME=labhub -e DB_USER=labhub -e DB_PASSWORD=test-only -e PGSSLMODE=disable \
    -e BACKUP_ONCE=1 -e BACKUP_INTERVAL_HOURS=24 -e BACKUP_KEEP=2 "$@" "$PG" bash /lh/backup-service.sh
}
in_target() { docker run --rm -v "$ID-target:/backups" "$PG" bash -c "$1"; }
# Names of verified backups (exactly <date>_<time>), oldest first.
verified() { in_target 'cd /backups && ls -1 | grep -E "^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$" | sort' || true; }
age() { in_target 'for d in /backups/*_*; do t=$(stat -c %Y "$d"); touch -d "@$((t - 90000))" "$d"; done'; sleep 1; }

out="$(service 2>&1)" && ok "empty database: service waits instead of failing" || { bad "empty database"; echo "$out"; }
[ -z "$(verified)" ] && ok "no backup of an empty database" || bad "backup of an empty database"

psql_db "create table beleg(id int primary key, text text); insert into beleg select g, 'zeile ' || g from generate_series(1, 500) g"
docker run --rm -v "$ID-objects:/objects" "$PG" bash -c 'mkdir -p /objects/ab && echo datei > /objects/ab/eins' >/dev/null

out="$(service -e OBJECT_STORE_FS_PATH=/objects 2>&1)" && ok "first run succeeds" || { bad "first run"; echo "$out"; }
first="$(verified)"
[ "$(wc -w <<< "$first" | tr -d ' ')" = 1 ] && ok "one verified backup: $first" || { bad "backups: $first"; echo "$out"; }
grep -q 'VERIFY OK' <<< "$out" && ok "test restore ran" || bad "no test restore in the log"
in_target "test -s /backups/$first/db.dump && cat /backups/$first/objects/ab/eins" | grep -qx datei && ok "database dump and files are in the backup" || bad "backup content"
[ "$(psql_db "select count(*) from pg_database where datname like 'labhub_verify%'")" = 0 ] && ok "scratch database removed" || bad "scratch database left over"

out="$(service -e OBJECT_STORE_FS_PATH=/objects 2>&1)" && [ "$(verified)" = "$first" ] && ok "not due: nothing new" || { bad "second run within the interval"; echo "$out"; }

in_target 'mkdir -p /backups/fremd && echo x > /backups/fremd/datei'
for _ in 1 2; do age; out="$(service 2>&1)" || { bad "due run"; echo "$out"; }; done
now="$(verified)"
[ "$(wc -w <<< "$now" | tr -d ' ')" = 2 ] && ! grep -qx "$first" <<< "$now" && ok "retention keeps the newest 2" || bad "retention: $now"
in_target 'test -f /backups/fremd/datei' && ok "foreign directory untouched" || bad "foreign directory removed"

# A test restore that fails (role without CREATEDB) must not count as a backup and must not push out good ones.
psql_db "create role nurlesen login password 'test-only'; grant pg_read_all_data to nurlesen"
age
if out="$(service -e DB_USER=nurlesen 2>&1)"; then bad "failed test restore reported as success"; echo "$out"; else ok "failed test restore: exit code not 0"; fi
grep -q 'FEHLER' <<< "$out" && ok "failure is in the log" || bad "no FEHLER line"
[ "$(verified)" = "$now" ] && ok "good backups kept, the unverified one does not count" || bad "after failure: $(verified)"
[ "$(in_target 'ls -d /backups/*.ungeprueft 2>/dev/null | wc -l' | tr -d ' ')" = 1 ] && ok "unverified backup kept for inspection" || bad "unverified backup missing"

[ "$fails" = 0 ] && echo "test-backup-service: ok" || echo "test-backup-service: Fehler"
exit "$fails"
