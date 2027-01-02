#!/usr/bin/env bash
# WP-ST8: Smoke-Test der Deploy-Kette gegen gebaute Images, in einem frischen Verzeichnis mit dem Inhalt des Branches `deploy`.
#
#   scripts/deploy-smoke.sh IMAGE [--mode 1|takeover|3]
#     IMAGE            Backend-Image (repo:tag); das Worker-Image heißt IMAGE-worker (beide lokal vorhanden oder ladbar)
#     --mode 1         Swarm, Hauptweg (Standard): deploy/swarm/setup.sh, settings.sh, update.sh, fehlerhaftes Update mit
#                      Rollback, Rückweg auf das erste Image, Sicherungsdienst mit Test-Restore, Speichergrenze,
#                      PostgreSQL-Upgrade auf 18; mit LH_SMOKE_DB_NODE zusätzlich der Umzug der Datenbank
#     --mode takeover  Bestand: Einrichtung mit den alten Skripten (Stand LH_SMOKE_LEGACY_REF), Daten anlegen, dann
#                      der alte Befehl deploy/update.sh aus dem neuen Stand; Daten und Secrets müssen bleiben
#     --mode 3         Compose
#   LH_SMOKE_PORT (18480), LH_SMOKE_STACK (lhsmoke<PID>); 8080 und labhub sind die Standardwerte der Skripte.
#   LH_SMOKE_SWARM_INIT=1 initialisiert Swarm, falls inaktiv (CI). LH_SMOKE_KEEP=1 räumt nicht auf.
#   LH_SMOKE_OLD_IMAGE   Image der Bestandsinstallation (takeover; Standard IMAGE)
#   LH_SMOKE_NEWEST=1    takeover aktualisiert ohne --image, also auf den neuesten Tag der Registry (IMAGE muss dieser sein)
#   LH_SMOKE_DB_NODE     zweiter Swarm-Knoten (Hostname), auf den move-db.sh die Datenbank umzieht (scripts/e2e-swarm-cluster.sh)
#   LH_SMOKE_MONITOR     update monitor per replica outside the failed-rollout cases (15s; production 60s)
#   LH_SMOKE_PART        mode 1 only: one part of the run, so that CI can run them side by side; empty = everything.
#                        update (settings, backup, update, failed rollouts), rollback (update.sh --rollback),
#                        db (backup service, memory limit, PostgreSQL upgrade, move of the database)
#   LH_SMOKE_STEP_TIMEOUT  Zeitlimit in Sekunden je Skriptaufruf (900; braucht `timeout`).
# Braucht: docker, curl, openssl, git. Bricht ab, wenn es den Stack oder seine Secrets schon gibt, statt etwas zu überschreiben.
# shellcheck disable=SC2015  # ok/fail geben immer 0 zurück, A && ok || fail ist hier eindeutig
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE="${1:?Aufruf: $0 IMAGE [--mode 1|takeover|3]}"; shift
MODE=1
while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="${2:?}"; shift 2 ;;
    *) echo "Unbekannte Option: $1" >&2; exit 64 ;;
  esac
done
case "$MODE" in 1|takeover|3) ;; *) echo "--mode 1, takeover oder 3" >&2; exit 64 ;; esac
PART="${LH_SMOKE_PART:-all}"
case "$PART" in all|update|rollback|db) ;; *) echo "LH_SMOKE_PART: update, rollback or db" >&2; exit 64 ;; esac
PORT="${LH_SMOKE_PORT:-18480}"
STACK="${LH_SMOKE_STACK:-lhsmoke$$}"
SHORT_MONITOR="${LH_SMOKE_MONITOR:-15s}"
OLD_IMAGE="${LH_SMOKE_OLD_IMAGE:-$IMAGE}"
# Letzter Stand von main mit den alten Skripten (deploy/.env, lh_*-Secrets).
LEGACY_REF="${LH_SMOKE_LEGACY_REF:-46c389c151e8619e93c833e8c71182acb5e4c404}"
DEFAULT_REPO=ghcr.io/magicalwig34653/lab-hub
W="$(mktemp -d)"
D="$W/d" # wie der Klon des Branches deploy auf dem Server
LABELED=0
OWN=0 # erst nach den Prüfungen darf aufgeräumt werden
EXTRA_IMAGES=()
fails=0
say() { printf '[smoke] %s\n' "$*"; }
ok() { say "ok   $*"; }
fail() { say "FAIL $*" >&2; fails=$((fails + 1)); }
die() { say "ABBRUCH: $*" >&2; exit 1; }
show() { sed 's/^/     /' "$1" >&2; }
# Wie `grep -q`, liest aber erst alles: grep beendet sich beim ersten Treffer, unter pipefail wird daraus manchmal ein Fehler.
match() { local all; all="$(cat)"; grep -q "$@" <<< "$all"; }
# Zeitlimit je Schritt, damit ein hängender Docker-Aufruf den Lauf nicht bis zum Job-Timeout blockiert
TO=(); command -v timeout >/dev/null && TO=(timeout "${LH_SMOKE_STEP_TIMEOUT:-900}")
compose() { docker compose --env-file "$D/.env" -f "$D/deploy/compose/compose.yaml" "$@"; }

# Diagnose bei Fehlern: Dienststatus und letzte Logzeilen (nur erfundene Smoke-Daten, Secrets stehen nie in Logs)
diag() {
  if [ "$MODE" = 3 ]; then
    compose ps -a >&2 2>/dev/null || true
    compose logs --tail 30 >&2 2>/dev/null || true
    return 0
  fi
  docker service ls --filter "label=com.docker.stack.namespace=$STACK" >&2 2>/dev/null || true
  for s in db migrate backend worker; do
    docker service ps --no-trunc --format "     [$s] {{.Name}} {{.CurrentState}} {{.Error}}" "${STACK}_$s" >&2 2>/dev/null || true
    docker service logs --tail 30 --raw "${STACK}_$s" 2>&1 | sed "s/^/     [$s] /" >&2 || true
  done
}

own_secrets() { docker secret ls --format '{{.Name}}' | grep -E "^(${STACK}_(db_password|secret_key|setup_token)(_v[0-9]+)?|lh_db_password|lh_secret_key)$" || true; }

cleanup() {
  [ "${LH_SMOKE_KEEP:-0}" = 1 ] && { say "LH_SMOKE_KEEP=1: $W und Stack $STACK bleiben stehen"; return; }
  if [ "$OWN" = 1 ]; then
    if [ "$MODE" = 3 ]; then
      compose down -v >/dev/null 2>&1 || true
    else
      docker stack rm "$STACK" >/dev/null 2>&1 || true
      for _ in $(seq 1 30); do [ -z "$(docker ps -aq --filter "label=com.docker.stack.namespace=$STACK")" ] && break; sleep 2; done
      for v in $(docker volume ls -q --filter "label=com.docker.stack.namespace=$STACK"); do docker volume rm "$v" >/dev/null 2>&1 || true; done
      for s in $(own_secrets); do docker secret rm "$s" >/dev/null 2>&1 || true; done
      # Vom Upgrade und Umzug angelegt, deshalb ohne Stack-Label.
      for v in $(docker volume ls -q | grep "^${STACK}_labhub-db-pg" || true); do docker volume rm "$v" >/dev/null 2>&1 || true; done
      for c in $(docker config ls --format '{{.Name}}' | grep "^${STACK}_bk_" || true); do docker config rm "$c" >/dev/null 2>&1 || true; done
      [ "$LABELED" = 0 ] || docker node update --label-rm labhub-db "$(docker info --format '{{.Swarm.NodeID}}')" >/dev/null 2>&1 || true
    fi
  fi
  for i in ${EXTRA_IMAGES[@]+"${EXTRA_IMAGES[@]}"}; do docker image rm "$i" >/dev/null 2>&1 || true; done
  rm -rf "$W"
}
trap cleanup EXIT

command -v curl >/dev/null || die "curl fehlt"
for i in "$IMAGE" "$IMAGE-worker" "$OLD_IMAGE" "$OLD_IMAGE-worker"; do
  docker image inspect "$i" >/dev/null 2>&1 || docker pull -q "$i" >/dev/null || die "Image $i fehlt"
done
if [ "$MODE" != 3 ]; then
  if [ "$(docker info --format '{{.Swarm.LocalNodeState}}')" = active ]; then
    [ -z "$(docker service ls -q --filter "label=com.docker.stack.namespace=$STACK")" ] || die "Stack $STACK läuft schon"
    [ -z "$(own_secrets)" ] || die "Docker-Secrets für $STACK gibt es schon (fremde Installation?)"
    [ -n "$(docker node ls --filter node.label=labhub-db=true -q)" ] || LABELED=1
  else
    [ "${LH_SMOKE_SWARM_INIT:-0}" = 1 ] || die "Swarm inaktiv (docker swarm init oder LH_SMOKE_SWARM_INIT=1)"
    LABELED=1
    [ "$MODE" = 1 ] || docker swarm init >/dev/null # in Betriebsart 1 macht das setup.sh --swarm-init selbst
  fi
fi
OWN=1

BASE="http://127.0.0.1:$PORT"
wait_ready() { for _ in $(seq 1 90); do curl -fsS --max-time 3 "$BASE/ready" >/dev/null 2>&1 && return 0; sleep 2; done; return 1; }
svc_env() {
  if [ "$MODE" = 3 ]; then docker inspect "$(compose ps -q "$1")" --format '{{range .Config.Env}}{{println .}}{{end}}'
  else docker service inspect "${STACK}_$1" --format '{{range .Spec.TaskTemplate.ContainerSpec.Env}}{{println .}}{{end}}'; fi
}
svc_secrets() { docker service inspect "${STACK}_$1" --format '{{range .Spec.TaskTemplate.ContainerSpec.Secrets}}{{println .SecretName}}{{end}}'; }
svc_image() { local i; i="$(docker service inspect "${STACK}_$1" --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}')"; printf '%s' "${i%%@*}"; }
ctr() {
  if [ "$MODE" = 3 ]; then compose ps -q "$1"
  else docker ps -q --filter "label=com.docker.swarm.service.name=${STACK}_$1" | sed -n 1p; fi
}
replicas() { docker service ls --filter "label=com.docker.stack.namespace=$STACK" --format '{{.Name}}={{.Replicas}}' | sort | tr '\n' ' '; }
# Card C60FB99A: the page can come from one replica and its scripts from the other. Through the published port the requests
# are spread over both; then each replica is asked for the files the page names.
start_files() {
  local out c file files n=0 bad=0 want
  if out="$(scripts/check-start-files.sh "$BASE" 10 2>&1)"; then ok "Startdateien über den Port: $out"; else fail "Startdateien über den Port: $out"; fi
  files="$(curl -fsS --max-time 5 "$BASE/" | grep -oE '_app/immutable/[A-Za-z0-9_./-]+\.(js|css)' | sort -u)" || true
  for c in $(docker ps -q --filter "label=com.docker.swarm.service.name=${STACK}_backend"); do
    n=$((n + 1))
    for file in $files; do docker exec "$c" curl -fsS --max-time 5 -o /dev/null "http://127.0.0.1:8080/$file" || bad=$((bad + 1)); done
  done
  # with a second active node (cluster suite) only the replicas of this node can be asked directly
  want="$(docker service ps "${STACK}_backend" --filter desired-state=running --filter "node=$(docker node inspect self --format '{{.ID}}')" -q | wc -l | tr -d ' ')"
  if [ -n "$files" ] && [ "$n" = "$want" ] && [ "$bad" = 0 ]; then ok "Startdateien auf jeder Replik dieses Knotens ($n)"; else fail "Startdateien: $n von $want Repliken gefragt, $bad Abrufe ohne 200"; fi
}
check_stack() { # erwartetes Backend-Image
  local r s
  wait_ready && ok "/ready 200" || fail "/ready"
  curl -fsS --max-time 3 "$BASE/health" >/dev/null && ok "/health 200" || fail "/health"
  curl -fsS --max-time 3 "$BASE/" | match -i '<html' && ok "PWA wird ausgeliefert" || fail "PWA"
  for _ in $(seq 1 45); do r="$(replicas)"; [[ "$r" == *"${STACK}_backend=2/2"* && "$r" == *"${STACK}_worker=1/1"* ]] && break; sleep 2; done
  [[ "$r" == *"${STACK}_backend=2/2"* && "$r" == *"${STACK}_worker=1/1"* ]] && ok "Repliken: $r" || fail "Repliken: $r"
  start_files
  [ "$(svc_image backend)" = "$1" ] && ok "backend läuft mit $1" || fail "backend läuft mit $(svc_image backend), erwartet $1"
  [ "$(svc_image worker)" = "$1-worker" ] && ok "worker läuft mit $1-worker" || fail "worker läuft mit $(svc_image worker)"
  for s in backend worker; do volume_writable "$s"; done
}
volume_writable() {
  local c; c="$(ctr "$1")"
  if [ -n "$c" ] && docker exec "$c" sh -c 'f=/var/lib/lab-hub/objects/.smoke-$$; touch "$f" && rm "$f"'; then ok "$1: Objekt-Volume für UID 10001 schreibbar"; else fail "$1: Objekt-Volume nicht schreibbar"; fi
}
run() { # Beschreibung Befehl... ; Ausgabe in $W/last.log
  local what="$1"; shift
  if ${TO[@]+"${TO[@]}"} "$@" > "$W/last.log" 2>&1 < /dev/null; then ok "$what"; else fail "$what"; show "$W/last.log"; diag; fi
}
refused() { local what="$1"; shift; if "$@" > "$W/last.log" 2>&1 < /dev/null; then fail "$what"; show "$W/last.log"; else ok "$what"; fi; }
probe_start() {
  rm -f "$W/stop"
  ( n=0; e=0; while [ ! -e "$W/stop" ]; do n=$((n + 1)); curl -fsS --max-time 2 "$BASE/ready" >/dev/null 2>&1 || e=$((e + 1)); sleep 0.5; done; echo "$n $e" > "$W/probe" ) &
  PROBE=$!
}
probe_stop() { # setzt PROBE_ERRS
  touch "$W/stop"; wait "$PROBE" || true
  local n=0
  read -r n PROBE_ERRS < "$W/probe" || PROBE_ERRS=0
  say "     Verfügbarkeit dabei: $PROBE_ERRS von $n Abfragen ohne 200"
}
copy_image() { # Quelle Ziel : gleiches Programm, anderer Digest
  printf 'FROM %s\nLABEL dev.labhub.smoke=%s\n' "$1" "$$" | docker build -q -t "$2" - >/dev/null
  EXTRA_IMAGES+=("$2")
}
export_deploy() { LH_DEPLOY_SRC=HEAD scripts/sync-deploy-branch.sh --export "$1" >/dev/null; }
# Card DCDF05FC: every rolling update waits `monitor` per replica, about 2 minutes each with the production 60s. The smoke
# shortens that window in its own copy of the stack files only; the failed-rollout cases run with the production value.
update_monitor() { # DURATION
  local f
  for f in "$D"/deploy/swarm/stack.yaml "$D"/deploy/swarm/stack.pinned.yaml; do
    sed -i.bak -E "s/^( *monitor:) .*/\1 $1/" "$f" && rm "$f.bak"
    grep -q " monitor: $1\$" "$f" || die "no update monitor in $f"
  done
}

# Genau der Befehl aus der Anleitung (`deploy/backup.sh`, ohne Angaben), danach Test-Restore dieser Sicherung.
backup_and_verify() {
  local dir key shown c
  c="$(ctr backend)"
  docker exec "$c" sh -c 'mkdir -p /var/lib/lab-hub/objects/smoke && echo datei-bleibt > /var/lib/lab-hub/objects/smoke/marker' || fail "Testdatei im Volume"
  rm -rf "${W:?}/home"; mkdir -p "$W/home"
  (cd "$D" && HOME="$W/home" ${TO[@]+"${TO[@]}"} deploy/backup.sh) > "$W/backup.log" 2>&1 < /dev/null \
    && ok "deploy/backup.sh ohne Angaben" || { fail "deploy/backup.sh"; show "$W/backup.log"; return 0; }
  dir="$(echo "$W"/home/labhub-backups/*)"
  [ -s "$dir/db.dump" ] && ok "Sicherung enthält die Datenbank ($(wc -c < "$dir/db.dump" | tr -d ' ') Bytes)" || fail "db.dump fehlt"
  if grep -q '^OBJECT_STORE=fs$' "$D/.env" 2>/dev/null; then
    [ "$(cat "$dir/objects/smoke/marker" 2>/dev/null)" = datei-bleibt ] && ok "Sicherung enthält die Dateien" || fail "Dateien fehlen in der Sicherung"
  fi
  (cd "$D" && ${TO[@]+"${TO[@]}"} deploy/restore.sh "$dir" --verify-only) > "$W/restore.log" 2>&1 < /dev/null \
    && ok "deploy/restore.sh --verify-only: Test-Restore bestanden" || { fail "Test-Restore"; show "$W/restore.log"; }
  shown="$(sed -n 's/^Anzeigen: //p' "$W/backup.log")"
  key="$(bash -c "$shown" 2>/dev/null || true)"
  [ -n "$key" ] && [ "$key" = "$(cat "$W"/saved/*secret_key)" ] && ok "genannter Befehl zeigt den Schlüssel" || fail "Befehl zum Schlüssel: $shown"
}
# ---- Datenbank ohne Handarbeit: Sicherungsdienst, Speichergrenze, Upgrade, Umzug
psql_net() { PGPASSWORD="$(cat "$W/saved/${STACK}_db_password")" docker run --rm --network "${STACK}_labhub" -e PGPASSWORD postgres:17 psql -h db -U labhub -d labhub -XAtq -v ON_ERROR_STOP=1 -c "$1"; }
# Namen der geprüften Sicherungen im Volume des Dienstes, älteste zuerst.
service_backups() { docker run --rm -v "${STACK}_labhub-backups:/b:ro" postgres:17 bash -c 'ls -1 /b | grep -E "^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$" | sort' 2>/dev/null || true; }
db_image() { local i; i="$(docker service inspect "${STACK}_db" --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}')"; printf '%s' "${i%%@*}"; }
db_limit() { docker service inspect "${STACK}_db" --format '{{.Spec.TaskTemplate.Resources.Limits.MemoryBytes}}'; }
marker_ok() { [ "$(psql_net 'select count(*) from smoke_marker')" = 100 ] && ok "Daten sind da ($1)" || fail "Daten fehlen ($1)"; }

smoke_backup_service() {
  local first
  say "== Sicherungsdienst"
  psql_net "create table smoke_marker(id int primary key); insert into smoke_marker select generate_series(1, 100)" >/dev/null && ok "Testdaten angelegt" || fail "Testdaten"
  for _ in $(seq 1 60); do first="$(service_backups | sed -n 1p)"; [ -n "$first" ] && break; sleep 3; done
  [ -n "$first" ] && ok "Dienst ${STACK}_backup hat von selbst gesichert: $first" || { fail "keine Sicherung vom Dienst"; docker service logs --tail 40 "${STACK}_backup" >&2 || true; }
  docker service logs "${STACK}_backup" 2>&1 | match 'VERIFY OK' && ok "mit Test-Restore" || fail "kein Test-Restore im Log"
  [ "$(psql_net "select count(*) from pg_database where datname like '%_verify%'")" = 0 ] && ok "Wegwerf-Datenbank entfernt" || fail "Wegwerf-Datenbank liegt noch"
  [ "$(svc_image backup 2>/dev/null)" = postgres:17 ] && ok "Sicherung mit dem Werkzeug der Datenbank-Version" || fail "Image des Sicherungsdienstes: $(svc_image backup)"
}

# Lists a host directory on another node (the smoke itself only reaches the manager).
node_ls() { # NODE DIR
  docker service create --detach --quiet --no-resolve-image --name lhsmoke_ls --restart-condition none --constraint "node.hostname == $1" \
    --mount "type=bind,source=$2,target=/b,readonly" postgres:17 ls -1 /b >/dev/null
  for _ in $(seq 1 30); do [[ "$(docker service ps lhsmoke_ls --format '{{.CurrentState}}')" == Complete* ]] && break; sleep 2; done
  docker service logs --raw lhsmoke_ls 2>&1 || true
  docker service rm lhsmoke_ls >/dev/null
}

# A host path as backup target while the database is on a node other than the manager: created there, backed up there; a path
# that cannot be created is reported by update.sh (exit 3).
smoke_backup_host_path() { # NODE
  local node="$1" dir=/srv/labhub-sicherung rc=0 i
  say "== Sicherungsziel als Host-Pfad auf $node (nicht der Manager)"
  svc_env backend | match -x 'BACKUP_INTERVAL_HOURS=12' && ok "Backend kennt den Abstand (Warnung in der App)" || fail "Backend ohne BACKUP_INTERVAL_HOURS"
  run "settings.sh --set BACKUP_TARGET=$dir" "$D/deploy/swarm/settings.sh" --set "BACKUP_TARGET=$dir"
  run "update.sh --force mit Host-Pfad" "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --force --yes
  grep -q "Sicherungsziel $dir auf dem Datenbank-Knoten angelegt" "$W/last.log" && ok "Pfad auf $node angelegt" || { fail "Pfad nicht angelegt"; show "$W/last.log"; }
  [ ! -e "$dir" ] && ok "auf dem Manager gibt es den Pfad nicht" || fail "Pfad liegt auf dem Manager"
  for ((i = 0; i < 40; i++)); do docker service logs "${STACK}_backup" 2>&1 | match 'Sicherung geprüft' && break; sleep 3; done
  node_ls "$node" "$dir" | match '^[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}_[0-9]\{6\}$' && ok "Sicherung liegt in $dir auf $node" || { fail "keine Sicherung in $dir"; docker service logs --tail 20 "${STACK}_backup" >&2 || true; }
  [ "$(psql_net "select (failure is null)::text || ' ' || (last_success_at > now() - interval '5 minutes')::text from backup_status")" = "true true" ] \
    && ok "Stand in der Datenbank: letzte Sicherung gut" || fail "backup_status: $(psql_net 'select * from backup_status')"

  say "== Sicherungsziel, das es auf $node nicht geben kann"
  run "settings.sh --set BACKUP_TARGET=/etc/hostname/x" "$D/deploy/swarm/settings.sh" --set BACKUP_TARGET=/etc/hostname/x
  "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --force --yes > "$W/last.log" 2>&1 < /dev/null || rc=$?
  [ "$rc" = 3 ] && ok "update.sh endet mit Exit 3" || { fail "update.sh: Exit $rc statt 3"; show "$W/last.log"; }
  grep -q 'Die Sicherung läuft NICHT' "$W/last.log" && ok "und meldet die stehende Sicherung" || { fail "keine Meldung"; show "$W/last.log"; }
  grep 'ACHTUNG' -A1 "$W/last.log" | tail -n 2 >&2 || true
  run "settings.sh --unset BACKUP_TARGET" "$D/deploy/swarm/settings.sh" --unset BACKUP_TARGET
  run "update.sh --force: Volume-Ziel läuft wieder" "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --force --yes
}

# Card 7DBE565C: a target on a disk that is too small, in the running stack. The service refuses and says so in the database, the
# upgrade is not started and nothing is stopped. Needs root to mount the small disk, so only in the throw-away swarm.
smoke_backup_no_space() {
  local dir=/srv/labhub-klein i before
  say "== Zu wenig Platz am Sicherungsziel"
  mkdir -p "$dir"; mount -t tmpfs -o size=300m tmpfs "$dir"
  run "settings.sh --set BACKUP_TARGET=$dir" "$D/deploy/swarm/settings.sh" --set "BACKUP_TARGET=$dir"
  run "update.sh --force mit zu kleinem Ziel" "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --force --yes
  psql_net "update backup_status set requested_at = now()" >/dev/null
  for ((i = 0; i < 40; i++)); do [ "$(psql_net 'select failure from backup_status')" != space ] || break; sleep 3; done
  [ "$(psql_net "select failure || ' ' || space_place || ' ' || (space_needed_bytes > space_free_bytes) from backup_status")" = "space target true" ] \
    && ok "Dienst lehnt ab, Grund für die App steht in der Datenbank" || { fail "backup_status: $(psql_net 'select * from backup_status')"; docker service logs --tail 20 "${STACK}_backup" >&2 || true; }
  [ -z "$(ls -A "$dir")" ] && ok "nichts angefangen, nichts liegt herum" || fail "im Ziel liegt: $(ls -A "$dir")"
  before="$(docker service inspect "${STACK}_db" --format '{{.Version.Index}}')"
  refused "update.sh --pg-major 18 ohne Platz abgelehnt" "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --pg-major 18 --yes
  grep -q 'Zu wenig Platz am Ziel' "$W/last.log" && grep -q 'Nicht begonnen' "$W/last.log" && ! grep -q 'Anwendung anhalten' "$W/last.log" \
    && ok "Upgrade nennt den fehlenden Platz und hält nichts an" || { fail "Meldung beim Upgrade"; show "$W/last.log"; }
  [ "$(docker service inspect "${STACK}_db" --format '{{.Version.Index}}')" = "$before" ] && marker_ok "nach der Ablehnung" || fail "Datenbank wurde angefasst"
  run "settings.sh --unset BACKUP_TARGET" "$D/deploy/swarm/settings.sh" --unset BACKUP_TARGET
  run "update.sh --force: Ziel mit Platz" "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --force --yes
  umount "$dir" 2>/dev/null || true
}

smoke_db_operations() {
  local before limit node
  say "== Aufbewahrung, Ziel und Abstand über settings.sh"
  run "settings.sh --set BACKUP_KEEP / BACKUP_INTERVAL_HOURS / DB_MEMORY_LIMIT" "$D/deploy/swarm/settings.sh" --set BACKUP_KEEP=3 --set BACKUP_INTERVAL_HOURS=12 --set DB_MEMORY_LIMIT=2G
  refused "settings.sh schützt PG_MAJOR" "$D/deploy/swarm/settings.sh" --set PG_MAJOR=18
  run "update.sh --force übernimmt sie" "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --force --yes
  svc_env backup | match -x 'BACKUP_KEEP=3' && svc_env backup | match -x 'BACKUP_INTERVAL_HOURS=12' && ok "Sicherungsdienst mit neuen Werten" || fail "Werte am Sicherungsdienst"
  [ "$(db_limit)" = 2147483648 ] && [ "$(psql_net 'show shared_buffers')" = 512MB ] && ok "Speichergrenze 2G, shared_buffers 512MB" || fail "Speicher: $(db_limit) / $(psql_net 'show shared_buffers')"
  run "settings.sh --unset DB_MEMORY_LIMIT" "$D/deploy/swarm/settings.sh" --unset DB_MEMORY_LIMIT
  run "update.sh --force (auto)" "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --force --yes
  limit="$(db_limit)"
  [ "$limit" = 1073741824 ] && ok "auto: kleiner Bestand bekommt 1G" || fail "auto-Speichergrenze: $limit"
  grep -q 'Bestand [0-9]* MB' "$W/last.log" && ok "Grenze aus der gemessenen Größe" || { fail "Größe nicht gemessen"; show "$W/last.log"; }
  marker_ok "nach den Einstellungen"

  [ -z "${LH_SMOKE_DB_NODE:-}" ] || smoke_backup_no_space

  say "== PostgreSQL 17 -> 18 mit update.sh"
  before="$(service_backups | wc -l | tr -d ' ')"
  run "update.sh --pg-major 18" "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --pg-major 18 --yes
  grep -q 'Kopie geprüft' "$W/last.log" && ok "Kopie zeilenweise geprüft" || { fail "Kopie nicht geprüft"; show "$W/last.log"; }
  grep -q 'VERIFY OK' "$W/last.log" && ok "Sicherung mit Test-Restore vor dem Upgrade" || fail "keine Sicherung vor dem Upgrade"
  [ "$(service_backups | wc -l | tr -d ' ')" -gt "$before" ] && ok "Sicherung liegt am Ziel" || fail "keine neue Sicherung am Ziel"
  [ "$(db_image)" = postgres:18 ] && ok "Datenbank läuft mit postgres:18" || fail "Image: $(db_image)"
  [ "$(psql_net 'show server_version_num')" -ge 180000 ] && ok "Server meldet 18" || fail "Version: $(psql_net 'show server_version')"
  marker_ok "nach dem Upgrade"
  grep -qx 'PG_MAJOR=18' "$D/.env" && grep -q '^DB_VOLUME=.*-pg18-' "$D/.env" && ok ".env: PG_MAJOR und neues Volume" || fail ".env: $(grep -E '^(PG_MAJOR|DB_VOLUME)=' "$D/.env")"
  docker volume inspect "${STACK}_labhub-db" >/dev/null 2>&1 && ok "altes Volume bleibt als Rückweg" || fail "altes Volume fehlt"
  check_stack "$IMAGE"
  run "update.sh --force nach dem Upgrade" "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --force --yes
  [ "$(db_image)" = postgres:18 ] && marker_ok "bleibt bei 18" || fail "Rückfall: $(db_image)"
  [ "$(svc_image backup)" = postgres:18 ] && ok "Sicherungsdienst folgt auf 18" || fail "Sicherungsdienst: $(svc_image backup)"

  if [ -n "${LH_SMOKE_DB_NODE:-}" ]; then
    node="$LH_SMOKE_DB_NODE"
    say "== Umzug der Datenbank auf $node"
    docker node update --availability active "$node" >/dev/null # bis hier leer, damit alles auf diesem Knoten lief
    refused "move-db.sh ohne geteilten Dateispeicher" "$D/deploy/swarm/move-db.sh" "$node" --yes
    run "move-db.sh $node" "$D/deploy/swarm/move-db.sh" "$node" --yes --files-shared
    [ "$(docker service ps "${STACK}_db" --filter desired-state=running --format '{{.Node}}' | sed -n 1p)" = "$node" ] && ok "Datenbank läuft auf $node" || fail "Datenbank nicht auf $node"
    [ "$(docker node ls --filter node.label=labhub-db=true --format '{{.Hostname}}')" = "$node" ] && ok "Label labhub-db umgezogen" || fail "Label: $(docker node ls --filter node.label=labhub-db=true --format '{{.Hostname}}')"
    marker_ok "nach dem Umzug"
    wait_ready && ok "/ready nach dem Umzug" || fail "/ready nach dem Umzug"
    run "update.sh --force nach dem Umzug" "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --force --yes
    marker_ok "auch nach einem weiteren Update"
    smoke_backup_host_path "$node"
  fi
}

# Nach einem gescheiterten Update: beide Dienste und die Env-Datei wieder auf dem Stand von vorher.
check_restored() { # erwartetes Image
  [ "$(svc_image backend)" = "$1" ] && ok "backend wieder $1" || fail "backend läuft mit $(svc_image backend), erwartet $1"
  [ "$(svc_image worker)" = "$1-worker" ] && ok "worker wieder $1-worker" || fail "worker läuft mit $(svc_image worker), erwartet $1-worker"
  grep -qx "LABHUB_IMAGE_TAG=${1##*:}" "$D/.env" && ok ".env: LABHUB_IMAGE_TAG=${1##*:}" \
    || fail ".env: $(grep '^LABHUB_IMAGE_TAG=' "$D/.env")"
  grep -q "${STACK}_worker läuft wieder mit $1-worker" "$W/last.log" && ok "Meldung nennt den Stand je Dienst" || { fail "Meldung ohne Stand je Dienst"; show "$W/last.log"; }
  wait_ready && ok "/ready nach dem Rollback" || fail "/ready nach dem Rollback"
}

# ---------------------------------------------------------------- Swarm: neue Installation, Update, Rollback
# Every part starts from its own fresh installation; without LH_SMOKE_PART one installation goes through all of them.
smoke_swarm() {
  case "$PART" in
    all) swarm_setup; swarm_update; swarm_rollback; swarm_db ;;
    update) swarm_setup; swarm_update ;;
    rollback) swarm_setup; swarm_rollback ;;
    db) swarm_setup; swarm_db ;;
  esac
}

swarm_db() {
  # the database steps need the test data; `update` has created it in a run of all parts
  [ "$PART" = all ] || smoke_backup_service
  smoke_db_operations
}

swarm_setup() {
  local envf="$D/.env" f setup_env=() setup_args
  export_deploy "$D"
  [ -x "$D/deploy/swarm/setup.sh" ] && [ ! -e "$D/backend" ] && ok "Deploy-Inhalt ohne Quellcode, Skripte ausführbar" || fail "Deploy-Inhalt"
  update_monitor "$SHORT_MONITOR"

  say "== Ersteinrichtung (Stack $STACK, Port $PORT)"
  setup_args=(--non-interactive --tag "${IMAGE##*:}" --save-generated "$W/saved")
  [ "$STACK" = labhub ] || setup_args+=(--stack "$STACK")
  [ "${LH_SMOKE_SWARM_INIT:-0}" != 1 ] || setup_args+=(--swarm-init)
  [ "${IMAGE%:*}" = "$DEFAULT_REPO" ] || setup_env+=("SETUP_LABHUB_IMAGE_REPO=${IMAGE%:*}")
  [ "$PORT" = 8080 ] || setup_env+=("SETUP_BACKEND_PORT=$PORT")
  env ${setup_env[@]+"${setup_env[@]}"} ${TO[@]+"${TO[@]}"} "$D/deploy/swarm/setup.sh" "${setup_args[@]}" > "$W/setup.log" 2>&1 < /dev/null \
    || { show "$W/setup.log"; diag; die "setup.sh fehlgeschlagen oder Zeitlimit überschritten"; }
  ok "deploy/swarm/setup.sh ${setup_args[*]}"
  check_stack "$IMAGE"
  grep -q 'Migration complete' "$W/setup.log" && ok "Migration vor dem Start durchgelaufen" || fail "Migration"
  [[ "$(ls -l "$envf")" == -rw-------* ]] && ok ".env hat Modus 600" || fail "Modus von .env"
  for f in "$W"/saved/*; do
    if grep -qF -- "$(cat "$f")" "$envf"; then fail "$(basename "$f") steht in .env"; else ok "$(basename "$f") nicht in .env"; fi
  done
  grep -q '^OBJECT_STORE=fs$' "$envf" && ok "OBJECT_STORE=fs für neue Installation" || fail "OBJECT_STORE=fs fehlt"
  svc_env backend | match '^SECRET_KEY=' && fail "SECRET_KEY als Klartext in der Dienst-Umgebung" || ok "SECRET_KEY nur als Secret-Datei"
}

swarm_update() {
  local image2 broken
  say "== Einstellungen"
  run "settings.sh --check" "$D/deploy/swarm/settings.sh" --check
  grep -q '0 Fehler, 0 Warnungen' "$W/last.log" && ok "frische Einrichtung: 0 Fehler, 0 Warnungen" || { fail "settings.sh --check warnt"; show "$W/last.log"; }
  say "== Sicherung"
  backup_and_verify
  smoke_backup_service
  say "== Einstellungen ändern"
  run "settings.sh --list" "$D/deploy/swarm/settings.sh" --list
  if grep -qF -- "$(cat "$W/saved/${STACK}_secret_key")" "$W/last.log"; then fail "settings.sh --list zeigt den Schlüssel"; else ok "settings.sh --list zeigt keine Geheimnisse"; fi
  refused "settings.sh lehnt Passwort in der Datei ab" "$D/deploy/swarm/settings.sh" --set DB_PASSWORD=x
  refused "settings.sh schützt die Passkey-Domain" "$D/deploy/swarm/settings.sh" --set WEBAUTHN_RP_ID=other.example
  run "settings.sh --set" "$D/deploy/swarm/settings.sh" --set DMS_OCR_ENABLED=false --set DMS_MAIL_HOST_ALLOWLIST=imap.example.org
  openssl rand -hex 24 | "$D/deploy/swarm/settings.sh" --secret SETUP_TOKEN > "$W/last.log" 2>&1 \
    && ok "settings.sh --secret SETUP_TOKEN" || { fail "settings.sh --secret"; show "$W/last.log"; }
  run "update.sh --force rollt die Änderung aus" "$D/deploy/swarm/update.sh" --tag "${IMAGE##*:}" --force --yes
  wait_ready && ok "/ready nach den Einstellungen" || fail "/ready nach den Einstellungen"
  svc_env backend | match -x 'DMS_OCR_ENABLED=false' && ok "Einstellung im Backend wirksam" || fail "DMS_OCR_ENABLED nicht übernommen"
  svc_env worker | match -x 'DMS_MAIL_HOST_ALLOWLIST=imap.example.org' && ok "IMAP-Positivliste am Worker" || fail "IMAP-Positivliste am Worker"
  svc_secrets backend | match -x "${STACK}_setup_token_v2" && ok "neues Einrichtungs-Token eingehängt" || fail "setup_token_v2 fehlt: $(svc_secrets backend | tr '\n' ' ')"
  docker secret inspect "${STACK}_setup_token" >/dev/null 2>&1 && fail "altes Einrichtungs-Token noch da" || ok "altes Einrichtungs-Token entfernt"

  say "== Alter Befehl"
  run "deploy/settings.sh --show läuft weiter" "$D/deploy/settings.sh" --show
  grep -q 'deploy/swarm/settings.sh' "$W/last.log" && ok "mit Hinweis auf den neuen Befehl" || fail "Hinweis fehlt"

  say "== Update auf ein zweites Image"
  image2="lab-hub-smoke:rollout$$"
  copy_image "$IMAGE" "$image2"; copy_image "$IMAGE-worker" "$image2-worker"
  probe_start
  run "update.sh auf neues Image" "$D/deploy/swarm/update.sh" --image "$image2" --yes
  grep -q 'Migration complete' "$W/last.log" && ok "Migration vor dem Rollout" || fail "Migration vor dem Rollout"
  grep -q '/ready -> 200' "$W/last.log" && ok "update.sh zeigt: /ready -> 200" || { fail "Bereitschaftszeile"; show "$W/last.log"; }
  probe_stop
  [ "$PROBE_ERRS" = 0 ] && ok "Update unterbrechungsfrei" || fail "Update mit $PROBE_ERRS Fehlern"
  check_stack "$image2"

  update_monitor 60s
  say "== Rollback: Image, dessen Server nicht startet (Migration läuft durch)"
  broken="lab-hub-smoke:kaputt$$"
  printf 'FROM %s\nENTRYPOINT ["/bin/sh","-c","[ \\"$1\\" = migrate ] && exec /usr/local/bin/docker-entrypoint.sh \\"$@\\"; echo smoke: Server startet nicht >&2; exit 1","--"]\n' "$IMAGE" \
    | docker build -q -t "$broken" - >/dev/null
  EXTRA_IMAGES+=("$broken")
  copy_image "$IMAGE-worker" "$broken-worker"
  probe_start
  refused "update.sh meldet das gescheiterte Rollout" ${TO[@]+"${TO[@]}"} "$D/deploy/swarm/update.sh" --image "$broken" --yes
  probe_stop
  [ "$PROBE_ERRS" = 0 ] && ok "Dienst blieb während des Rollbacks erreichbar" || fail "Ausfall beim Rollback ($PROBE_ERRS Fehler)"
  check_restored "$image2"

  say "== Rollback: Image, dessen Worker nicht startet (Server läuft)"
  broken="lab-hub-smoke:ohneworker$$"
  copy_image "$image2" "$broken"
  # Break the entrypoint script itself: the stack overrides the image ENTRYPOINT for the worker.
  printf 'FROM %s\nUSER 0\nRUN printf "#!/bin/sh\\nexit 1\\n" > /usr/local/bin/docker-entrypoint.sh\nUSER labhub\n' "$image2-worker" \
    | docker build -q -t "$broken-worker" - >/dev/null
  EXTRA_IMAGES+=("$broken-worker")
  refused "update.sh meldet den gescheiterten Worker" ${TO[@]+"${TO[@]}"} "$D/deploy/swarm/update.sh" --image "$broken" --yes
  check_restored "$image2"

  update_monitor "$SHORT_MONITOR"
  say "== Rückweg auf das erste Image von Hand"
  run "update.sh --image $IMAGE" "$D/deploy/swarm/update.sh" --image "$IMAGE" --yes
  check_stack "$IMAGE"

}

swarm_rollback() {
  local image2
  say "== update.sh --rollback"
  image2="${IMAGE%:*}:vorwaerts$$"
  copy_image "$IMAGE" "$image2"; copy_image "$IMAGE-worker" "$image2-worker"
  run "update.sh --image $image2" "$D/deploy/swarm/update.sh" --image "$image2" --yes
  run "update.sh --rollback" "$D/deploy/swarm/update.sh" --rollback --yes
  check_stack "$IMAGE"

  # Card 6C642911: the previous version does not know the newest job kind. LH_SMOKE_PREVIOUS_IMAGE takes a real older
  # image (backend and -worker); without it a stand-in worker refuses webhook.deliver the way an old worker does.
  say "== update.sh --rollback auf eine Vorversion ohne die Job-Art webhook.deliver"
  local previous="${IMAGE%:*}:vorher$$"
  if [ -n "${LH_SMOKE_PREVIOUS_IMAGE:-}" ]; then
    docker pull -q "$LH_SMOKE_PREVIOUS_IMAGE" >/dev/null && docker pull -q "$LH_SMOKE_PREVIOUS_IMAGE-worker" >/dev/null || die "Vorversion nicht ladbar"
    copy_image "$LH_SMOKE_PREVIOUS_IMAGE" "$previous"; copy_image "$LH_SMOKE_PREVIOUS_IMAGE-worker" "$previous-worker"
  else
    copy_image "$IMAGE" "$previous"
    docker build -q -t "$previous-worker" - >/dev/null <<OLD
FROM $IMAGE-worker
USER 0
RUN mv /usr/local/bin/docker-entrypoint.sh /usr/local/bin/real-entrypoint.sh && printf '%s\\n' '#!/bin/sh' \\
  'case ",\$3," in *,webhook.deliver,*) case "\$3" in *probe.unknown) x=,probe.unknown ;; *) x= ;; esac' \\
  'echo "Kein Handler für: webhook.deliver\$x" >&2; exit 1 ;; esac' \\
  'exec /usr/local/bin/real-entrypoint.sh "\$@"' > /usr/local/bin/docker-entrypoint.sh && chmod 755 /usr/local/bin/docker-entrypoint.sh
USER labhub
OLD
    EXTRA_IMAGES+=("$previous-worker")
  fi
  EXTRA_IMAGES+=("$previous")
  run "update.sh --image Vorversion" "$D/deploy/swarm/update.sh" --image "$previous" --yes
  run "update.sh --image $image2" "$D/deploy/swarm/update.sh" --image "$image2" --yes
  run "update.sh --rollback auf die Vorversion" "$D/deploy/swarm/update.sh" --rollback --yes
  check_stack "$previous"
  docker service logs "${STACK}_worker" 2>&1 | match 'does not know job kind webhook.deliver' && ok "Worker der Vorversion läuft ohne webhook.deliver" || fail "Worker-Log ohne Hinweis"
  run "update.sh --image $IMAGE" "$D/deploy/swarm/update.sh" --image "$IMAGE" --yes
  check_stack "$IMAGE"
}

# ---------------------------------------------------------------- Swarm: Bestand der alten Skripte übernehmen
smoke_takeover() {
  local target="$IMAGE" update_args
  git cat-file -e "$LEGACY_REF^{commit}" 2>/dev/null || die "Stand $LEGACY_REF fehlt (git fetch --depth=1 origin $LEGACY_REF)"
  mkdir -p "$D"; git archive "$LEGACY_REF" deploy | tar -x -C "$D"

  say "== Bestand: Einrichtung mit den alten Skripten ($OLD_IMAGE)"
  env LH_MODE=1 LH_STACK="$STACK" LH_IMAGE="$OLD_IMAGE" LH_DOMAIN=localhost LH_HTTPS=no LH_BACKEND_PORT="$PORT" \
    LH_REPLICAS=2 LH_WORKER_REPLICAS=1 LH_LABEL_DB_NODE=yes LH_START=yes LH_PROCEED=y \
    ${TO[@]+"${TO[@]}"} "$D/deploy/setup.sh" --non-interactive --save-generated "$W/saved" > "$W/setup.log" 2>&1 < /dev/null \
    || { show "$W/setup.log"; diag; die "alte Einrichtung fehlgeschlagen"; }
  wait_ready && ok "Bestand läuft" || { diag; die "Bestand wird nicht bereit"; }
  psql_cmd() { docker exec "$(ctr db)" psql -U labhub -d labhub -Atc "$1"; }
  psql_cmd "create table smoke_marker(v text); insert into smoke_marker values ('bestand bleibt')" >/dev/null \
    && ok "Testdaten in der Datenbank angelegt" || die "Testdaten nicht angelegt"
  cp "$D/deploy/.env" "$W/env.before"

  say "== git pull: neue Skripte, deploy/.env bleibt"
  export_deploy "$W/new"; cp -R "$W/new"/. "$D"/
  update_monitor "$SHORT_MONITOR"
  say "== Sicherung vor der Umstellung"
  backup_and_verify
  if [ "$target" = "$OLD_IMAGE" ] && [ "${LH_SMOKE_NEWEST:-0}" != 1 ]; then
    target="lab-hub-smoke:takeover$$"
    copy_image "$IMAGE" "$target"; copy_image "$IMAGE-worker" "$target-worker"
  fi
  if [ "${LH_SMOKE_NEWEST:-0}" = 1 ]; then update_args=(--yes); else update_args=(--image "$target" --yes); fi
  run "update.sh --dry-run erkennt den Bestand" "$D/deploy/swarm/update.sh" --dry-run "${update_args[@]}"
  grep -q 'Bestand erkannt' "$W/last.log" && [ ! -e "$D/.env" ] && ok "Probelauf ändert nichts" || { fail "Probelauf"; show "$W/last.log"; }

  say "== Alter Befehl: deploy/update.sh ${update_args[*]}"
  probe_start
  run "deploy/update.sh ${update_args[*]}" "$D/deploy/update.sh" "${update_args[@]}" --skip-backup-check
  probe_stop # die Datenbank startet dabei einmal neu (neuer Aufbau), eine kurze Lücke ist erwartet
  grep -q 'Hinweis: deploy/update.sh heißt jetzt deploy/swarm/update.sh' "$W/last.log" && ok "mit Hinweis auf den neuen Befehl" || fail "Hinweis fehlt"
  grep -q 'Bestand übernommen' "$W/last.log" && ok "Bestand übernommen" || fail "Übernahme nicht gemeldet"
  [ -f "$D/.env" ] && ok ".env angelegt" || fail ".env fehlt"
  cmp -s "$D/deploy/.env" "$W/env.before" && ok "deploy/.env unverändert" || fail "deploy/.env geändert"
  check_stack "$target"
  svc_secrets backend | match -x lh_db_password && svc_secrets backend | match -x lh_secret_key \
    && ok "vorhandene Secrets lh_db_password und lh_secret_key weiter benutzt" || fail "Secrets: $(svc_secrets backend | tr '\n' ' ')"
  [ "$(psql_cmd 'select v from smoke_marker')" = "bestand bleibt" ] && ok "Daten sind noch da" || fail "Daten fehlen"
  run "settings.sh --check nach der Übernahme" "$D/deploy/swarm/settings.sh" --check

  say "== Zweiter Lauf: nichts mehr zu übernehmen"
  run "update.sh --force" "$D/deploy/swarm/update.sh" --tag "${target##*:}" --force --yes
  grep -q 'Bestand übernommen' "$W/last.log" && fail "zweite Übernahme" || ok "keine zweite Übernahme"
  wait_ready && ok "/ready danach" || fail "/ready danach"
}

# ---------------------------------------------------------------- Compose
smoke_compose() {
  local image2 s code
  export_deploy "$D"
  [ -x "$D/deploy/setup.sh" ] && [ -x "$D/deploy/settings.sh" ] && [ ! -e "$D/backend" ] && ok "Deploy-Inhalt ohne Quellcode, Skripte ausführbar" || fail "Deploy-Inhalt"
  say "setup.sh (Compose, Port $PORT) …"
  env LH_MODE=3 LH_STACK="$STACK" LH_IMAGE="$IMAGE" LH_DOMAIN=localhost LH_HTTPS=no LH_BACKEND_PORT="$PORT" \
    LH_START=yes LH_PROCEED=y \
    ${TO[@]+"${TO[@]}"} "$D/deploy/setup.sh" --non-interactive --save-generated "$W/saved" > "$W/setup.log" 2>&1 \
    || { show "$W/setup.log"; diag; die "setup.sh fehlgeschlagen oder Zeitlimit überschritten"; }
  ok "setup.sh"
  wait_ready && ok "/ready 200" || fail "/ready"
  curl -fsS --max-time 3 "$BASE/health" >/dev/null && ok "/health 200" || fail "/health"
  curl -fsS --max-time 3 "$BASE/" | match -i '<html' && ok "PWA wird ausgeliefert" || fail "PWA"
  for s in lh_db_password lh_secret_key; do
    [ -s "$W/saved/$s" ] || { fail "$s nicht gesichert"; continue; }
    if grep -qF -- "$(cat "$W/saved/$s")" "$D/.env"; then fail "$s steht in .env"; else ok "$s nicht in .env"; fi
  done
  grep -q '^OBJECT_STORE=fs$' "$D/.env" && ok "OBJECT_STORE=fs für neue Installation" || fail "OBJECT_STORE=fs fehlt in .env"
  code="$(docker inspect "$(compose ps -aq migrate)" --format '{{.State.ExitCode}}')"
  [ "$code" = 0 ] && ok "Migration Exit 0" || fail "Migration Exit $code"
  for s in backend worker; do volume_writable "$s"; done

  run "settings.sh --check" "$D/deploy/settings.sh" --check
  run "settings.sh --show" "$D/deploy/settings.sh" --show
  grep -q 'lh_secret_key .*vorhanden' "$W/last.log" && ok "settings.sh --show nennt Secrets ohne Wert" || fail "settings.sh --show"
  if grep -qF -- "$(cat "$W/saved/lh_secret_key")" "$W/last.log"; then fail "settings.sh --show zeigt den Schlüssel"; fi
  refused "settings.sh lehnt Passwort in .env ab" "$D/deploy/settings.sh" --set DB_PASSWORD=x
  refused "settings.sh schützt die Passkey-Domain" "$D/deploy/settings.sh" --set WEBAUTHN_RP_ID=other.example
  run "settings.sh --set … --apply" "$D/deploy/settings.sh" --set DMS_OCR_ENABLED=false --set DMS_MAIL_HOST_ALLOWLIST=imap.example.org --setup-token new --apply
  wait_ready && ok "/ready nach settings --apply" || fail "/ready nach settings --apply"
  for _ in $(seq 1 30); do svc_env backend | match -x 'DMS_OCR_ENABLED=false' && break; sleep 2; done
  svc_env backend | match -x 'DMS_OCR_ENABLED=false' && ok "Einstellung im Backend wirksam" || fail "DMS_OCR_ENABLED nicht übernommen"
  svc_env worker | match -x 'DMS_MAIL_HOST_ALLOWLIST=imap.example.org' && ok "IMAP-Positivliste am Worker" || fail "IMAP-Positivliste am Worker"
  svc_env backend | match '^SETUP_TOKEN=.\{48\}$' && ok "Einrichtungs-Token gesetzt" || fail "Einrichtungs-Token"
  "$D/deploy/settings.sh" --setup-token off > /dev/null 2>&1 && ! grep -q '^SETUP_TOKEN=' "$D/.env" && ok "Einrichtungs-Token entfernt" || fail "--setup-token off"

  image2="lab-hub-smoke:rollout$$"
  copy_image "$IMAGE" "$image2"; copy_image "$IMAGE-worker" "$image2-worker"
  run "update.sh auf neues Image" "$D/deploy/update.sh" --image "$image2" --yes --skip-backup-check
  grep -q "^LABHUB_IMAGE=$image2$" "$D/.env" && ok "LABHUB_IMAGE nachgeführt" || fail "LABHUB_IMAGE"
  wait_ready && ok "/ready nach dem Update" || fail "/ready nach dem Update"
}

case "$MODE" in
  1) smoke_swarm ;;
  takeover) smoke_takeover ;;
  3) smoke_compose ;;
esac

if [ "$fails" != 0 ]; then diag; say "$fails Fehler"; exit 1; fi
say "alles grün (Betriebsart $MODE, Teil $PART, $IMAGE)"
