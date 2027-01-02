#!/usr/bin/env bash
# Update a running Swarm stack to the newest published backend image: find the newest `sha-<commit>` tag on GHCR,
# show what is new since the running image (change list in the image, see changes.sh), take the cross-host deployment
# lock (lock.sh), write the tag into the env file (LABHUB_IMAGE_TAG), run the migration job with the new image
# (scripts/swarm-deploy.sh, which takes the lock over), then watch the rolling update and the readiness check.
# Deployment lock: checked before the confirmation (who holds it, since when, what to do; an orphaned lock can be released
# after typing "freigeben", never with --yes) and taken after it; after the wait the script checks again whether the env
# file changed, the tag is live already or (after UPDATE_RECHECK_AFTER seconds, default 60) a newer tag exists.
# If swarm-deploy.sh fails, the env file is restored from its .bak copy.
# If the rollout fails, backend and worker are both put back on the previous image and the env file is restored.
# Exit code: 0 done and ready, 1 failed (previous state restored), 2 rolled out but /ready does not answer with 200.
# An installation of the old scripts (deploy/.env) is taken over on the first run (takeover.sh), nothing to do by hand.
#
# Usage: deploy/swarm/update.sh [options]
#   --env-file FILE   stack variables (default: .env in the project root; the old deploy/swarm/stack.env for one more version)
#   --tag TAG         use this tag (e.g. sha-6c074f7 or 0.1.0) instead of looking up the newest sha- tag
#   --rollback        go back to the tag that ran before the last update (LABHUB_IMAGE_TAG_PREVIOUS in the env file)
#   --image REF       like --tag, with the repository (repo:tag), for own registries; kept from the old update.sh
#   --stack NAME      stack name (default: labhub)
#   --dry-run         only show what would happen and what is new (no file change, no deploy)
#   --force           also redeploy when the tag did not change (e.g. after settings.sh)
#   --pg-major N      upgrade the PostgreSQL in the stack to major version N now (default: the version of these scripts,
#                     deploy/swarm/db.sh). Backup with test restore first, then a checked copy into a new volume (db.sh);
#                     lab-hub is not reachable during the copy, the old volume stays as the way back.
#   --yes             do not ask for confirmation
#
# How the newest tag is found: the CI workflow publishes `latest` together with `sha-<7 chars of the commit>` for every fully tested
# main (and semver tags for v* tags). The sha tag whose digest equals `latest` is the newest build. It is found in constant
# time via the image label org.opencontainers.image.revision (verified against the digest of `latest`); comparing all tags is
# only a fallback. Needs curl and docker. With the database in the stack the service `backup` saves it on its own; update.sh asks
# for a manual backup (deploy/backup.sh, docs/DEPLOYMENT.md) only without a running service or after a failed backup.
# Exit code 3: the update is done, but the backup service does not run.
#
# Abweichungen von Todolino (Karte 612327B0): Namen und Tag-Schema, Übernahme des Bestands, --image (alter Befehl),
# „Was ist neu“ aus lab-hubs eigenem changes.sh, zusätzlich wird auf den Dienst worker gewartet und bei einem Fehler auch
# er zurückgesetzt (samt Env-Datei), Bereitschaft unter /ready nach Statuscode.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
STACK=labhub
STACK_SET=0
ENV_FILE=""
TAG=""
IMAGE_ARG=""
DRY=0
FORCE=0
YES=0
ROLLBACK=0
PG_WANTED=""
# shellcheck disable=SC2034 # liest lib.sh
FOLLOW_TAG=latest
WAIT_SECONDS=600
RECHECK_AFTER="${UPDATE_RECHECK_AFTER:-60}"

# shellcheck source=secrets.sh
. "$SCRIPT_DIR/secrets.sh"

while [ $# -gt 0 ]; do
  case "$1" in
    --env-file) need_value "$@"; ENV_FILE="$2"; shift 2 ;;
    --tag) need_value "$@"; TAG="$2"; shift 2 ;;
    --image) need_value "$@"; IMAGE_ARG="$2"; shift 2 ;;
    --rollback) ROLLBACK=1; shift ;;
    --stack) need_value "$@"; STACK="$2"; STACK_SET=1; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --force) FORCE=1; shift ;;
    --pg-major) need_value "$@"; PG_WANTED="$2"; shift 2 ;;
    --yes|-y) YES=1; shift ;;
    -h|--help) sed -n '2,35p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unbekannte Option: $1 (siehe --help)" >&2; exit 64 ;;
  esac
done
[[ "$STACK" =~ ^[a-z][a-z0-9-]*$ ]] || { echo "Ungültiger Stack-Name: $STACK" >&2; exit 64; }

START_TIME=$(date +%s)
elapsed() { local t=$(( $(date +%s) - START_TIME )); printf '%02d:%02d' $((t / 60)) $((t % 60)); }
say() { printf '[%s] %s\n' "$(elapsed)" "$*"; }
STEP=0; STEPS=6
step() { STEP=$((STEP + 1)); printf '\n[%s] == Schritt %d/%d: %s\n' "$(elapsed)" "$STEP" "$STEPS" "$*"; }
die() { echo "[$(elapsed)] Fehler: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 is required"; }
need curl
[ "$DRY" = 1 ] || need docker
# Abweichung von Todolino: ohne Zugriff sähe es sonst aus, als fehlten die Secrets.
[ "$DRY" = 1 ] || docker info >/dev/null 2>&1 || die "Docker antwortet nicht. Läuft Docker, und darf dieser Benutzer es benutzen (sonst mit sudo starten)? Nichts geändert."
if [ -n "$IMAGE_ARG" ]; then
  [ -z "$TAG" ] || die "--image und --tag nicht zusammen angeben"
  [[ "${IMAGE_ARG##*/}" == *:* ]] || die "--image braucht die Form repository:tag"
  TAG="${IMAGE_ARG##*:}"
fi

# shellcheck source=takeover.sh
. "$SCRIPT_DIR/takeover.sh"
if [ -z "$ENV_FILE" ]; then
  ENV_FILE="$(env_default_file "$REPO_ROOT")"
  if { ! env_is_install "$ENV_FILE" || is_legacy_env "$ENV_FILE"; } && is_legacy_env "$REPO_ROOT/deploy/.env"; then ENV_FILE="$REPO_ROOT/deploy/.env"; fi
  [ -f "$ENV_FILE" ] || die "no .env found in ${REPO_ROOT}; run deploy/swarm/setup.sh first or pass --env-file"
  is_legacy_env "$ENV_FILE" || env_default_note "$REPO_ROOT" "$ENV_FILE"
fi
[ -f "$ENV_FILE" ] || die "env file not found: $ENV_FILE"
TAKEN_OVER=0
if is_legacy_env "$ENV_FILE"; then
  NEW_ENV="$(env_default_file "$REPO_ROOT")"
  if env_is_install "$NEW_ENV" && ! is_legacy_env "$NEW_ENV"; then
    say "Bestand ist schon übernommen: ${NEW_ENV} gilt, ${ENV_FILE} wird nicht mehr gelesen."
    env_default_note "$REPO_ROOT" "$NEW_ENV"
    ENV_FILE="$NEW_ENV"
  else
    OLD_ENV="$ENV_FILE"
    if [ "$DRY" = 1 ]; then
      ENV_FILE="$(mktemp -d)/.env"
      TAKEOVER_DRY=1 takeover_env "$OLD_ENV" "$ENV_FILE" || exit 1
      say "Bestand erkannt (${OLD_ENV}): würde nach ${REPO_ROOT}/.env übernommen."
    else
      ENV_FILE="$REPO_ROOT/.env"
      takeover_env "$OLD_ENV" "$ENV_FILE" || exit 1
      say "Bestand übernommen: ${OLD_ENV} -> ${ENV_FILE} (die alte Datei bleibt liegen)."
    fi
    TAKEN_OVER=1
    FORCE=1 # der Stack muss einmal auf den neuen Aufbau, auch bei gleichem Tag
  fi
fi
# Halb fertige Einrichtung vor dem ersten Fehler melden (deutscher Klartext, ohne Bash-Meldung "parameter null or not set").
env_incomplete_report "$ENV_FILE" || exit 1
[ "$DRY" = 1 ] || env_missing_secrets_report "$ENV_FILE" || exit 1

[ "$DRY" = 1 ] || drop_fixed_env "$ENV_FILE"

# setup.sh records the stack name as LABHUB_STACK; --stack wins.
if [ "$STACK_SET" = 0 ]; then
  env_stack="$(sed -n 's/^LABHUB_STACK=//p' "$ENV_FILE" | tail -n 1 | tr -d "\"'")"
  if [ -n "$env_stack" ]; then STACK="$env_stack"; fi
  [[ "$STACK" =~ ^[a-z][a-z0-9-]*$ ]] || die "Ungültiger Stack-Name: $STACK"
fi

# Image repository: LABHUB_IMAGE_REPO from the env file or --image, else the default in stack.yaml.
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"
# shellcheck source=lock.sh
. "$SCRIPT_DIR/lock.sh"
# shellcheck source=db.sh
. "$SCRIPT_DIR/db.sh"
DEFAULT_BASE="$(stack_image_base)"
[ -n "$DEFAULT_BASE" ] || die "cannot read the image name from stack.yaml"
IMAGE_BASE="$(env_file_value "$ENV_FILE" LABHUB_IMAGE_REPO)"; IMAGE_BASE="${IMAGE_BASE:-$DEFAULT_BASE}"
CURRENT_BASE="$IMAGE_BASE"
[ -z "$IMAGE_ARG" ] || IMAGE_BASE="${IMAGE_ARG%:*}"
# shellcheck disable=SC2034 # liest lib.sh
REPO="${IMAGE_BASE#ghcr.io/}"
env_tag() { local t; t="$(sed -n 's/^LABHUB_IMAGE_TAG=//p' "$ENV_FILE" | tail -n 1 | tr -d "\"'")"; printf '%s' "${t:-latest}"; }
CURRENT_TAG="$(env_tag)"
CURRENT_IMAGE="${CURRENT_BASE}:${CURRENT_TAG}"

if [ "$ROLLBACK" = 1 ]; then
  [ -z "$TAG" ] || die "--rollback nicht zusammen mit --tag oder --image"
  TAG="$(env_file_value "$ENV_FILE" LABHUB_IMAGE_TAG_PREVIOUS)"
  [ -n "$TAG" ] || die "Kein Vorgänger gemerkt (LABHUB_IMAGE_TAG_PREVIOUS fehlt in ${ENV_FILE}); Tag selbst angeben: --tag"
fi

step "Neuesten Image-Stand suchen"
TAG_FROM_LOOKUP=0
if [ -z "$TAG" ]; then
  [[ "$IMAGE_BASE" == ghcr.io/* ]] || die "Den neuesten Tag gibt es nur für ghcr.io; für ${IMAGE_BASE} --tag angeben."
  find_newest_sha_tag; TAG_FROM_LOOKUP=1
else
  say "Stand aus --tag/--rollback: ${TAG}"
fi

# PostgreSQL major upgrade due? Only for the database in the stack.
PG_UPGRADE=""
PG_CURRENT="$(env_file_value "$ENV_FILE" PG_MAJOR)"; PG_CURRENT="${PG_CURRENT:-17}"
if [ -n "$PG_WANTED" ]; then
  [[ "$PG_WANTED" =~ ^[1-9][0-9]$ ]] || die "--pg-major braucht eine Hauptversion wie 18"
  [ "$(env_file_value "$ENV_FILE" DB_IN_STACK)" != false ] || die "--pg-major: die Datenbank läuft nicht im Stack (DB_IN_STACK=false)"
  [ "$PG_WANTED" -ge "$PG_CURRENT" ] || die "--pg-major ${PG_WANTED} ist älter als die laufende Version ${PG_CURRENT}; zurück geht nur über eine Sicherung"
fi
if [ "$(env_file_value "$ENV_FILE" DB_IN_STACK)" != false ] && [ "${PG_WANTED:-$PG_TARGET}" -gt "$PG_CURRENT" ]; then
  PG_UPGRADE="${PG_WANTED:-$PG_TARGET}"; FORCE=1
fi
NEW_IMAGE="${IMAGE_BASE}:${TAG}"
echo "Stack:     ${STACK}"
echo "Env-Datei: ${ENV_FILE}"
echo "Bisher:    ${CURRENT_IMAGE}"
echo "Neu:       ${NEW_IMAGE}"
[ -z "$PG_UPGRADE" ] || echo "Datenbank: PostgreSQL ${PG_CURRENT} -> ${PG_UPGRADE} (Sicherung vorher, lab-hub ist währenddessen nicht erreichbar)"

# Tag the backend runs now (empty in a dry run or without the service).
LIVE_TAG=""
if [ "$DRY" = 0 ]; then LIVE_TAG="$(running_backend_tag "${STACK}_backend")"; fi
[ -z "$LIVE_TAG" ] || echo "Aktiv:     ${STACK}_backend läuft mit ${LIVE_TAG}"
[ "$IMAGE_BASE" = "$CURRENT_BASE" ] || FORCE=1
if [ "$TAG" = "$CURRENT_TAG" ] && [ "$FORCE" = 0 ]; then
  if [ -n "$LIVE_TAG" ] && [ "$LIVE_TAG" != "$TAG" ]; then
    echo "Die Env-Datei nennt schon ${TAG}, ${STACK}_backend läuft aber mit ${LIVE_TAG} (z. B. nach einem abgebrochenen Update). Das Update wird ausgeführt."
  else
    echo "Schon auf dem neuesten Stand, nichts zu tun (trotzdem ausrollen: --force)."
    exit 0
  fi
elif [ "$LIVE_TAG" = "$TAG" ] && [ "$FORCE" = 0 ]; then
  echo "${STACK}_backend läuft bereits mit ${TAG}; nichts zu tun. Die Env-Datei nennt noch ${CURRENT_TAG}."
  echo "Zum Angleichen (mit erneuter Migration und Rollout): update.sh --tag ${TAG} --force"
  exit 0
fi

# Deployment lock: an existing one is explained; an orphaned one can be released after typing "freigeben" (never with
# --yes). Returns only when the lock was released, otherwise the run ends here, before anything is changed.
handle_existing_lock() {
  local answer
  lock_report update
  if [ "$LOCK_STATE" = orphan ]; then
    if [ "$YES" = 1 ]; then
      echo "Mit --yes wird keine Sperre freigegeben. Nach Prüfung: docker config rm ${LOCK_ID} (oder update.sh ohne --yes starten)."
    else
      printf 'Verwaiste Sperre %s jetzt freigeben? Zum Freigeben „freigeben“ eintippen, alles andere bricht ab: ' "$LOCK_ID"
      read -r answer || answer=""
      if [ "$answer" = freigeben ]; then
        # Removed by id: if the lock was replaced meanwhile, the new one stays.
        docker config rm "$LOCK_ID" >/dev/null || die "Freigabe fehlgeschlagen; die Sperre wurde inzwischen ersetzt oder entfernt. update.sh neu starten."
        say "Sperre ${LOCK_ID} freigegeben."
        return 0
      fi
    fi
  fi
  echo "Abgebrochen."
  exit 1
}
LOCK_HELD=0; LOCK_HANDED=0; TAG_WRITTEN=0; DEPLOYED=0
on_exit() {
  if [ "$TAG_WRITTEN" = 1 ] && [ "$DEPLOYED" = 0 ] && [ -f "${ENV_FILE}.bak" ]; then
    cat "${ENV_FILE}.bak" > "$ENV_FILE"
    echo "[$(elapsed)] Env-Datei aus ${ENV_FILE}.bak zurückgespielt (LABHUB_IMAGE_TAG=$(env_tag)); es wurde nichts ausgerollt oder das Deploy ist gescheitert." >&2
  fi
  if [ "$LOCK_HELD" = 1 ] && [ "$LOCK_HANDED" = 0 ]; then lock_release_own || true; fi
}
if [ "$DRY" = 0 ]; then
  trap on_exit EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if lock_read; then handle_existing_lock; fi
fi
# What is new: the change list the CI put into the new image (label de.labhub.changes), from the running image on.
# changes.sh pulls the new image (also in a dry run) and never fails.
echo
"$SCRIPT_DIR/changes.sh" "${CURRENT_BASE}:${LIVE_TAG:-$CURRENT_TAG}" "$NEW_IMAGE" || true
echo

if [ "$DRY" = 1 ]; then
  [ -z "$PG_UPGRADE" ] || echo "Probelauf: würde zuerst sichern und PostgreSQL auf ${PG_UPGRADE} heben."
  echo "Probelauf: würde LABHUB_IMAGE_TAG=${TAG} setzen, migrieren und dann ${STACK}_backend und ${STACK}_worker aktualisieren."
  exit 0
fi

step "Bestätigen"
ASKED_AT=$(date +%s)
# The backup service replaces the manual backup, as long as it runs and its last backup was good.
backup_wanted() { # as db_defaults: without BACKUP_ENABLED, on exactly when the database runs in the stack
  local enabled; enabled="$(env_file_value "$ENV_FILE" BACKUP_ENABLED)"
  if [ -z "$enabled" ]; then [ "$(env_file_value "$ENV_FILE" DB_IN_STACK)" = false ] || enabled=true; fi
  [ "$enabled" = true ]
}
question="Datenbank gesichert (deploy/backup.sh)? Update jetzt starten?"
if backup_wanted; then
  hours="$(env_file_value "$ENV_FILE" BACKUP_INTERVAL_HOURS)"
  if ! backup_service_running; then
    echo "Achtung: Der Sicherungsdienst ${STACK}_backup läuft nicht (docker service ps ${STACK}_backup). Vorher von Hand sichern: deploy/backup.sh"
  else
    last="$(db_backup_last)"
    if [[ "$last" == *FEHLER* ]]; then
      echo "Achtung: Die letzte Sicherung ist fehlgeschlagen: $last"
      echo "Vorher von Hand sichern: deploy/backup.sh"
    else
      echo "Sicherung: Der Dienst ${STACK}_backup sichert alle ${hours:-24} h mit Test-Restore."
      echo "Letzte Meldung: ${last:-noch keine}"
      question="Update jetzt starten?"
    fi
  fi
fi
if [ "$YES" = 0 ]; then
  printf '%s [j/N] ' "$question"
  read -r answer || answer=""
  case "$answer" in y|Y|yes|j|J|ja) ;; *) echo "Abgebrochen."; exit 1 ;; esac
else
  say "Keine Rückfrage (--yes)."
fi

step "Deploy-Sperre nehmen und erneut prüfen"
if ! lock_acquire update.sh "$TAG"; then
  lock_read || die "could not create the deployment lock $(lock_name): ${LOCK_ERR}"
  handle_existing_lock
  lock_acquire update.sh "$TAG" || die "could not create the deployment lock $(lock_name) after the release: ${LOCK_ERR}"
fi
LOCK_HELD=1
say "Deploy-Sperre $(lock_name) gehalten."
# Things may have changed while the confirmation waited.
[ "$(env_tag)" = "$CURRENT_TAG" ] || die "Die Env-Datei wurde während der Bestätigung geändert: LABHUB_IMAGE_TAG ist jetzt $(env_tag) (vorher ${CURRENT_TAG}). Nichts geändert; update.sh neu starten."
LIVE_NOW="$(running_backend_tag "${STACK}_backend")"
if [ "$LIVE_NOW" = "$TAG" ] && [ "$LIVE_NOW" != "$LIVE_TAG" ] && [ "$FORCE" = 0 ]; then
  say "${STACK}_backend läuft inzwischen bereits mit ${TAG} (ein anderer Deploy war schneller). Nichts geändert."
  exit 0
fi
if [ "$TAG_FROM_LOOKUP" = 1 ] && [ $(( $(date +%s) - ASKED_AT )) -ge "$RECHECK_AFTER" ]; then
  NEWEST="$(find_newest_sha_tag >/dev/null 2>&1 && printf '%s' "$TAG")" || NEWEST=""
  if [ -z "$NEWEST" ]; then say "Neuester Tag nach der Wartezeit nicht prüfbar (Registry); es bleibt bei ${TAG}."
  elif [ "$NEWEST" != "$TAG" ]; then die "Während der Bestätigung kam ein neuerer Tag: ${NEWEST} (bestätigt war ${TAG}). Nichts geändert; update.sh neu starten."
  else say "Nach der Wartezeit geprüft: ${TAG} ist weiter der neueste Tag."; fi
fi

if [ -n "$PG_UPGRADE" ]; then
  say "PostgreSQL ${PG_CURRENT} -> ${PG_UPGRADE}"
  # In a sub-shell with the env file loaded; it writes PG_MAJOR and DB_VOLUME into the env file only after the switch.
  # shellcheck disable=SC1090
  if ! (set -a; . "$ENV_FILE"; set +a; export STACK; db_replace "$ENV_FILE" "$PG_UPGRADE" ""); then
    die "Upgrade der Datenbank nicht durchgeführt (Meldung oben); das Update wird nicht fortgesetzt."
  fi
fi

step "Neuen Stand in ${ENV_FILE} schreiben"
cp "$ENV_FILE" "${ENV_FILE}.bak"
TAG_WRITTEN=1
TMP="$(mktemp "${ENV_FILE}.XXXXXX")"
awk -v tag="$TAG" 'BEGIN{done=0} /^LABHUB_IMAGE_TAG=/ {print "LABHUB_IMAGE_TAG=" tag; done=1; next} {print} END{if(!done) print "LABHUB_IMAGE_TAG=" tag}' "$ENV_FILE" > "$TMP"
# Vorgänger für --rollback: nur ein fester Tag, nie "latest", und nur im selben Repository.
PREVIOUS="${LIVE_TAG:-$CURRENT_TAG}"
if [ "$IMAGE_BASE" != "$CURRENT_BASE" ] || [ "$PREVIOUS" != "$TAG" ]; then
  { grep -v '^LABHUB_IMAGE_TAG_PREVIOUS=' "$TMP" || true; } > "$TMP.prev"; mv "$TMP.prev" "$TMP"   # ein älterer Eintrag wäre falsch
  if [ "$IMAGE_BASE" = "$CURRENT_BASE" ] && [ "$PREVIOUS" != latest ]; then echo "LABHUB_IMAGE_TAG_PREVIOUS=$PREVIOUS" >> "$TMP"; fi
fi
if [ "$IMAGE_BASE" != "$CURRENT_BASE" ]; then
  { grep -v '^LABHUB_IMAGE_REPO=' "$TMP" || true; echo "LABHUB_IMAGE_REPO=$IMAGE_BASE"; } > "$TMP.repo"; mv "$TMP.repo" "$TMP"
fi
cat "$TMP" > "$ENV_FILE"; rm -f "$TMP"
say "LABHUB_IMAGE_TAG=${TAG} geschrieben (vorherige Env-Datei: ${ENV_FILE}.bak)."

step "Migrieren und rollend aktualisieren (scripts/swarm-deploy.sh)"
# Only the env file counts for the public URL; a PUBLIC_BASE_URL exported in the caller's shell (e.g. for another app) must not leak in.
unset PUBLIC_BASE_URL
set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a
export LABHUB_IMAGE_TAG="$TAG" STACK LABHUB_DEPLOY_LOCK_TOKEN="$LOCK_TOKEN"
remember_services "$STACK"
# swarm-deploy.sh takes the lock over (same token) and releases it, or keeps it while a migration state is uncertain.
LOCK_HANDED=1
# Nach einem gescheiterten Update: alle Dienste und die Env-Datei auf den Stand von vorher, dann in Klartext sagen, was
# läuft und wo die Ursache steht. $1: Dienst für die Ursache (leer: der gescheiterte).
give_up() {
  local restored=0
  restore_services "$STACK" || restored=1
  cat "${ENV_FILE}.bak" > "$ENV_FILE"
  TAG_WRITTEN=0
  say "${ENV_FILE} steht wieder auf LABHUB_IMAGE_TAG=$(env_tag)."
  echo
  if [ "$restored" = 0 ]; then echo "Das Update wurde nicht übernommen. lab-hub läuft mit dem Stand von vorher."
  else echo "Nicht alle Dienste sind zurück, siehe die Befehle oben."; fi
  echo "Ursache ansehen:  docker service ps ${1:-$FAILED_SERVICE} --no-trunc"
}
if ! "$SCRIPT_DIR/../../scripts/swarm-deploy.sh"; then
  echo
  say "Das Update auf ${TAG} ist schon vor dem Rollout gescheitert (Version nicht ladbar oder Migration fehlgeschlagen, Meldung oben)."
  give_up "${STACK}_migrate"
  exit 1
fi
DEPLOYED=1

step "Rollout abwarten und Ergebnis prüfen"
BACKEND="${STACK}_backend"
# In einer Unter-Shell, damit ein gescheitertes Rollout hier aufgefangen wird.
if ! (wait_for_rollout "$BACKEND" "$WAIT_SECONDS" && wait_for_pinned_rollout "${BACKEND}-pinned" "$WAIT_SECONDS" &&
      wait_for_pinned_rollout "${STACK}_worker" "$WAIT_SECONDS"); then
  echo
  say "Das Update auf ${TAG} ist gescheitert. Ich stelle den Stand von vorher wieder her."
  give_up ""
  echo "Änderungen der Datenbank-Migration bleiben bestehen; der alte Stand läuft damit weiter."
  exit 1
fi
# Rotierte Secrets: die alten erst jetzt entfernen, nachdem das Rollout geklappt hat (settings.sh hat sie vorgemerkt).
sec_retire_run "$ENV_FILE" "$STACK"
docker service ps "$BACKEND" --filter desired-state=running --format 'table {{.Name}}\t{{.Node}}\t{{.Image}}\t{{.CurrentState}}'

if ! check_ready "${PUBLIC_BASE_URL:-${PUBLIC_URL:-}}" "${BACKEND_PORT:-8080}" "$STACK"; then
  echo
  echo "Fehler: ${TAG} ist ausgerollt, aber lab-hub meldet sich nicht bereit." >&2
  echo "Ursache ansehen:  docker service logs ${STACK}_backend --tail 50" >&2
  [ "$TAG" = "$CURRENT_TAG" ] || echo "Zurück auf vorher:  deploy/swarm/update.sh --rollback" >&2
  exit 2
fi
if ! check_object_store "$STACK"; then
  echo
  echo "Fehler: ${TAG} ist ausgerollt, aber der S3-Speicher funktioniert nicht: Hochladen schlägt fehl." >&2
  echo "Angaben korrigieren (deploy/swarm/settings.sh, docs/ANLEITUNG-S3.md), dann: deploy/swarm/update.sh --force" >&2
  exit 2
fi
[ "$TAKEN_OVER" = 0 ] || say "Ab jetzt gelten deploy/swarm/update.sh und deploy/swarm/settings.sh mit ${ENV_FILE}."
if backup_wanted && ! backup_service_running; then
  echo
  # shellcheck disable=SC1090
  (set -a; . "$ENV_FILE"; set +a; db_defaults; backup_service_warning) >&2
  exit 3
fi
say "Fertig nach $(elapsed)."
