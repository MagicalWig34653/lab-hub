#!/usr/bin/env bash
# WP-ST8: Smoke-Test der Deploy-Kette gegen gebaute Images, in einem frischen Verzeichnis mit dem Inhalt des Branches `deploy`.
# Ablauf: setup.sh (nicht interaktiv) -> Migration, /health, /ready, PWA, Repliken, Objekt-Volume, keine Secrets in .env
#         -> settings.sh (--check, Ablehnungen, --set/--setup-token, --apply) -> update.sh auf ein zweites Image (Rollout) -> Aufräumen.
#
#   scripts/deploy-smoke.sh IMAGE [--mode 1|3]
#     IMAGE       Backend-Image; das Worker-Image heißt IMAGE-worker (beide lokal vorhanden oder ladbar)
#     --mode 1    Swarm mit PostgreSQL im Stack (Standard, Hauptweg); 3 = Compose
#   LH_SMOKE_PORT (Standard 18480), LH_SMOKE_SWARM_INIT=1 initialisiert Swarm, falls inaktiv (CI), LH_SMOKE_KEEP=1 räumt nicht auf,
#   LH_SMOKE_STEP_TIMEOUT Zeitlimit in Sekunden für setup.sh, settings.sh --apply und update.sh (Standard 900; braucht `timeout`).
# Braucht: docker, curl, openssl. Legt globale Docker-Secrets lh_db_password/lh_secret_key an: nicht auf einem Rechner mit
# echter LAB-hub-Installation im selben Swarm ausführen (bricht dann ab, statt etwas zu überschreiben).
# shellcheck disable=SC2015  # ok/fail geben immer 0 zurück, A && ok || fail ist hier eindeutig
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE="${1:?Aufruf: $0 IMAGE [--mode 1|3]}"; shift
MODE=1
while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="${2:?}"; shift 2 ;;
    *) echo "Unbekannte Option: $1" >&2; exit 64 ;;
  esac
done
case "$MODE" in 1|3) ;; *) echo "--mode 1 oder 3" >&2; exit 64 ;; esac
PORT="${LH_SMOKE_PORT:-18480}"
STACK="lhsmoke$$"
W="$(mktemp -d)"
LABELED=0
IMAGE2=""
fails=0
say() { printf '[smoke] %s\n' "$*"; }
ok() { say "ok   $*"; }
fail() { say "FAIL $*" >&2; fails=$((fails + 1)); }
die() { say "ABBRUCH: $*" >&2; exit 1; }
# Zeitlimit je Schritt, damit ein hängender Docker-Aufruf den Lauf nicht bis zum Job-Timeout blockiert
TO=(); command -v timeout >/dev/null && TO=(timeout "${LH_SMOKE_STEP_TIMEOUT:-900}")
# Diagnose bei Fehlern: Dienststatus und letzte Logzeilen (nur erfundene Smoke-Daten, Secrets stehen nie in Logs)
diag() {
  if [ "$MODE" = 3 ]; then
    docker compose --env-file "$W/deploy/.env" -f "$W/deploy/compose/compose.yaml" ps -a >&2 2>/dev/null || true
    docker compose --env-file "$W/deploy/.env" -f "$W/deploy/compose/compose.yaml" logs --tail 30 >&2 2>/dev/null || true
    return 0
  fi
  docker service ls --filter "label=com.docker.stack.namespace=$STACK" >&2 2>/dev/null || true
  for s in db migrate backend worker; do
    docker service ps --no-trunc --format "     [$s] {{.Name}} {{.CurrentState}} {{.Error}}" "${STACK}_$s" >&2 2>/dev/null || true
    docker service logs --tail 30 --raw "${STACK}_$s" 2>&1 | sed "s/^/     [$s] /" >&2 || true
  done
}

cleanup() {
  [ "${LH_SMOKE_KEEP:-0}" = 1 ] && { say "LH_SMOKE_KEEP=1: $W und Stack $STACK bleiben stehen"; return; }
  if [ "$MODE" = 3 ]; then
    docker compose --env-file "$W/deploy/.env" -f "$W/deploy/compose/compose.yaml" down -v >/dev/null 2>&1 || true
  else
    docker stack rm "$STACK" >/dev/null 2>&1 || true
    for _ in $(seq 1 30); do [ -z "$(docker ps -aq --filter "label=com.docker.stack.namespace=$STACK")" ] && break; sleep 2; done
    for v in $(docker volume ls -q --filter "label=com.docker.stack.namespace=$STACK"); do docker volume rm "$v" >/dev/null 2>&1 || true; done
    docker secret rm lh_db_password lh_secret_key >/dev/null 2>&1 || true
    [ "$LABELED" = 0 ] || docker node update --label-rm labhub-db "$(docker info --format '{{.Swarm.NodeID}}')" >/dev/null 2>&1 || true
  fi
  [ -z "$IMAGE2" ] || docker image rm "$IMAGE2" "$IMAGE2-worker" >/dev/null 2>&1 || true
  rm -rf "$W"
}
trap cleanup EXIT

command -v curl >/dev/null || die "curl fehlt"
for i in "$IMAGE" "$IMAGE-worker"; do docker image inspect "$i" >/dev/null 2>&1 || docker pull -q "$i" >/dev/null || die "Image $i fehlt"; done
if [ "$MODE" = 1 ]; then
  if [ "$(docker info --format '{{.Swarm.LocalNodeState}}')" != active ]; then
    [ "${LH_SMOKE_SWARM_INIT:-0}" = 1 ] || die "Swarm inaktiv (docker swarm init oder LH_SMOKE_SWARM_INIT=1)"
    docker swarm init >/dev/null
  fi
  for s in lh_db_password lh_secret_key; do ! docker secret inspect "$s" >/dev/null 2>&1 || die "Docker-Secret $s existiert schon (fremde Installation?)"; done
  [ -n "$(docker node ls --filter node.label=labhub-db=true -q)" ] || LABELED=1
fi

# 1) Frisches Verzeichnis mit dem Inhalt des Deploy-Branches (aus dem aktuellen Stand)
LH_DEPLOY_SRC=HEAD scripts/sync-deploy-branch.sh --export "$W" >/dev/null
[ -x "$W/deploy/setup.sh" ] && [ -x "$W/deploy/settings.sh" ] && [ ! -e "$W/backend" ] && ok "Deploy-Inhalt ohne Quellcode, Skripte ausführbar" || fail "Deploy-Inhalt"

# 2) Einrichtung
say "setup.sh (Betriebsart $MODE, Stack $STACK, Port $PORT) …"
env LH_MODE="$MODE" LH_STACK="$STACK" LH_IMAGE="$IMAGE" LH_DOMAIN=localhost LH_HTTPS=no LH_BACKEND_PORT="$PORT" \
  LH_REPLICAS=2 LH_WORKER_REPLICAS=1 LH_LABEL_DB_NODE=yes LH_START=yes LH_PROCEED=y \
  ${TO[@]+"${TO[@]}"} "$W/deploy/setup.sh" --non-interactive --save-generated "$W/saved" > "$W/setup.log" 2>&1 \
  || { sed 's/^/     /' "$W/setup.log" >&2; diag; die "setup.sh fehlgeschlagen oder Zeitlimit überschritten"; }
ok "setup.sh"
BASE="http://127.0.0.1:$PORT"
wait_ready() { for _ in $(seq 1 90); do curl -fsS --max-time 3 "$BASE/ready" >/dev/null 2>&1 && return 0; sleep 2; done; return 1; }
wait_ready && ok "/ready 200" || fail "/ready"
curl -fsS --max-time 3 "$BASE/health" >/dev/null && ok "/health 200" || fail "/health"
curl -fsS --max-time 3 "$BASE/" | grep -qi '<html' && ok "PWA wird ausgeliefert" || fail "PWA"

# Geheimnisse: erzeugt, gesichert, aber nie in .env
for s in lh_db_password lh_secret_key; do
  [ -s "$W/saved/$s" ] || { fail "$s nicht gesichert"; continue; }
  if grep -qF -- "$(cat "$W/saved/$s")" "$W/deploy/.env"; then fail "$s steht in .env"; else ok "$s nicht in .env"; fi
done
grep -q '^OBJECT_STORE=fs$' "$W/deploy/.env" && ok "OBJECT_STORE=fs für neue Installation" || fail "OBJECT_STORE=fs fehlt in .env"

if [ "$MODE" = 1 ]; then
  svc_env() { docker service inspect "${STACK}_$1" --format '{{range .Spec.TaskTemplate.ContainerSpec.Env}}{{println .}}{{end}}'; }
  states="$(docker service ps "${STACK}_migrate" --format '{{.CurrentState}}')"
  grep -q '^Complete' <<< "$states" && ok "Migrationsjob Complete" || fail "Migrationsjob: $states"
  for _ in $(seq 1 30); do
    [ "$(docker service ls --filter "name=${STACK}_backend" --format '{{.Replicas}}')" = "2/2" ] && \
    [ "$(docker service ls --filter "name=${STACK}_worker" --format '{{.Replicas}}')" = "1/1" ] && break; sleep 2
  done
  r="$(docker service ls --filter "label=com.docker.stack.namespace=$STACK" --format '{{.Name}}={{.Replicas}}' | sort | tr '\n' ' ')"
  [[ "$r" == *"${STACK}_backend=2/2"* && "$r" == *"${STACK}_worker=1/1"* ]] && ok "Repliken: $r" || fail "Repliken: $r"
  docker network inspect "${STACK}_labhub" --format '{{.Driver}}' 2>/dev/null | grep -qx overlay && ok "Overlay-Netz ${STACK}_labhub" || fail "Overlay-Netz"
  for s in backend worker; do svc_env "$s" | grep -qx 'OBJECT_STORE=fs' && ok "$s: OBJECT_STORE=fs" || fail "$s: OBJECT_STORE"; done
  svc_env backend | grep -q '^SECRET_KEY=' && fail "SECRET_KEY als Klartext in der Dienst-Umgebung" || ok "SECRET_KEY nur als Secret-Datei"
  ctr() { docker ps -q --filter "label=com.docker.swarm.service.name=${STACK}_$1" | head -n1; }
else
  svc_env() { docker inspect "$(docker compose --env-file "$W/deploy/.env" -f "$W/deploy/compose/compose.yaml" ps -q "$1")" --format '{{range .Config.Env}}{{println .}}{{end}}'; }
  code="$(docker inspect "$(docker compose --env-file "$W/deploy/.env" -f "$W/deploy/compose/compose.yaml" ps -aq migrate)" --format '{{.State.ExitCode}}')"
  [ "$code" = 0 ] && ok "Migration Exit 0" || fail "Migration Exit $code"
  ctr() { docker compose --env-file "$W/deploy/.env" -f "$W/deploy/compose/compose.yaml" ps -q "$1"; }
fi
for s in backend worker; do
  c="$(ctr "$s")"
  if [ -n "$c" ] && docker exec "$c" sh -c 'f=/var/lib/lab-hub/objects/.smoke-$$; touch "$f" && rm "$f"'; then ok "$s: Objekt-Volume für UID 10001 schreibbar"; else fail "$s: Objekt-Volume nicht schreibbar"; fi
done

# 3) Einstellungen
"$W/deploy/settings.sh" --check > "$W/s.log" 2>&1 && ok "settings.sh --check" || { fail "settings.sh --check"; sed 's/^/     /' "$W/s.log" >&2; }
"$W/deploy/settings.sh" --show > "$W/s.log" 2>&1 && grep -q 'lh_secret_key .*vorhanden' "$W/s.log" && ok "settings.sh --show nennt Secrets ohne Wert" || fail "settings.sh --show"
if grep -qF -- "$(cat "$W/saved/lh_secret_key")" "$W/s.log"; then fail "settings.sh --show zeigt den Schlüssel"; fi
! "$W/deploy/settings.sh" --set DB_PASSWORD=x >/dev/null 2>&1 && ok "settings.sh lehnt Passwort in .env ab" || fail "settings.sh nahm ein Passwort an"
! "$W/deploy/settings.sh" --set WEBAUTHN_RP_ID=other.example >/dev/null 2>&1 && ok "settings.sh schützt die Passkey-Domain" || fail "Passkey-Domain geändert"
${TO[@]+"${TO[@]}"} "$W/deploy/settings.sh" --set DMS_OCR_ENABLED=false --set DMS_MAIL_HOST_ALLOWLIST=imap.example.org --setup-token new --apply > "$W/s.log" 2>&1 \
  && ok "settings.sh --set … --apply" || { fail "settings.sh --apply"; sed 's/^/     /' "$W/s.log" >&2; diag; }
wait_ready && ok "/ready nach settings --apply" || fail "/ready nach settings --apply"
for _ in $(seq 1 30); do svc_env backend | grep -qx 'DMS_OCR_ENABLED=false' && break; sleep 2; done
svc_env backend | grep -qx 'DMS_OCR_ENABLED=false' && ok "Einstellung im Backend wirksam" || fail "DMS_OCR_ENABLED nicht übernommen"
svc_env worker | grep -qx 'DMS_MAIL_HOST_ALLOWLIST=imap.example.org' && ok "IMAP-Positivliste am Worker" || fail "IMAP-Positivliste am Worker"
svc_env backend | grep -q '^SETUP_TOKEN=.\{48\}$' && ok "Einrichtungs-Token gesetzt" || fail "Einrichtungs-Token"
"$W/deploy/settings.sh" --setup-token off > /dev/null 2>&1 && ! grep -q '^SETUP_TOKEN=' "$W/deploy/.env" && ok "Einrichtungs-Token entfernt" || fail "--setup-token off"

# 4) Update auf ein zweites Image (anderer Digest), Rollout mit Verfügbarkeitsmessung
IMAGE2="lab-hub-smoke:rollout$$"
printf 'FROM %s\nLABEL dev.labhub.smoke=%s\n' "$IMAGE" "$$" | docker build -q -t "$IMAGE2" - >/dev/null
printf 'FROM %s\nLABEL dev.labhub.smoke=%s\n' "$IMAGE-worker" "$$" | docker build -q -t "$IMAGE2-worker" - >/dev/null
( n=0; e=0; while [ ! -e "$W/stop" ]; do n=$((n + 1)); curl -fsS --max-time 2 "$BASE/ready" >/dev/null 2>&1 || e=$((e + 1)); sleep 0.5; done; echo "$n $e" > "$W/probe" ) &
PROBE=$!
${TO[@]+"${TO[@]}"} "$W/deploy/update.sh" --image "$IMAGE2" --yes --skip-backup-check > "$W/u.log" 2>&1 && ok "update.sh auf neues Image" \
  || { fail "update.sh"; sed 's/^/     /' "$W/u.log" >&2; diag; }
touch "$W/stop"; wait "$PROBE" || true
read -r probes errs < "$W/probe" || { probes=0; errs=0; }
say "     Verfügbarkeit während des Rollouts: $errs von $probes Abfragen ohne 200"
if [ "$MODE" = 1 ] && [ "$errs" -gt 0 ]; then fail "Rollout nicht unterbrechungsfrei ($errs Fehler)"; fi
grep -q "^LABHUB_IMAGE=$IMAGE2$" "$W/deploy/.env" && ok "LABHUB_IMAGE nachgeführt" || fail "LABHUB_IMAGE"
if [ "$MODE" = 1 ]; then
  for s in backend worker; do
    img="$(docker service inspect "${STACK}_$s" --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}')"
    [[ "$img" == "$IMAGE2"* ]] && ok "$s läuft mit dem neuen Image" || fail "$s Image: $img"
  done
  grep -q 'Migration abgeschlossen' "$W/u.log" && ok "Migration vor dem Rollout" || fail "Migration vor dem Rollout"
fi
wait_ready && ok "/ready nach dem Update" || fail "/ready nach dem Update"

if [ "$fails" != 0 ]; then diag; say "$fails Fehler"; exit 1; fi
say "alles grün (Betriebsart $MODE, $IMAGE)"
