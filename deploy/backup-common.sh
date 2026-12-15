#!/usr/bin/env bash
# Gemeinsame Funktionen für backup.sh und restore.sh (WP-H2). Wird nur eingebunden (source), nicht direkt aufgerufen.
# Konfiguration nur über Umgebung: DB_HOST, DB_PORT, DB_USER, DB_PASSWORD oder DB_PASSWORD_FILE (wie das Backend);
# LH_PG_CONTAINER (optional): Name eines Docker-Containers, in dem pg_dump/pg_restore/psql ausgeführt werden
# (wenn auf dem Host kein PostgreSQL-Client installiert ist; dann entfallen -h/-p, der Container verbindet lokal).
# Ohne diese Angaben erkennt lh_install_detect eine Swarm-Installation neben den Skripten und setzt sie selbst.
# Das Passwort wird nur als Umgebungsvariable PGPASSWORD weitergereicht, nie als Argument, nie ausgegeben.

lh_die() { echo "FEHLER: $*" >&2; exit 1; }
lh_info() { echo "$*" >&2; }

lh_env_value() { sed -n "s/^$2=//p" "$1" | tail -n 1 | tr -d "\"'\r"; }
# Container eines Dienstes der erkannten Installation auf diesem Knoten (leer: läuft hier nicht).
lh_container() { docker ps -q --filter "label=com.docker.swarm.service.name=${LH_STACK}_$1" | sed -n 1p; }

# shellcheck source=swarm/secrets.sh
. "$(dirname "${BASH_SOURCE[0]}")/swarm/secrets.sh"

# lh_install_detect DEPLOY_VERZEICHNIS: liest die .env des Stacks, vor der Umstellung die .env der alten Skripte,
# und setzt DB_*, LH_STACK, LH_OBJECT_STORE sowie LH_PG_CONTAINER (PostgreSQL im Stack) oder LH_PG_IMAGE (extern).
# Rückgabe 1: Angaben kommen aus der Umgebung oder es gibt hier keine Swarm-Installation.
lh_install_detect() {
  local env in_stack
  [ -z "${DB_NAME:-}${DB_HOST:-}${LH_PG_CONTAINER:-}" ] || return 1
  local root
  root="$(cd "$1/.." && pwd)"
  env="$(env_default_file "$root")"
  if env_is_install "$env" && ! env_is_old_layout "$env"; then
    in_stack="$(lh_env_value "$env" DB_IN_STACK)"
  else
    env="$(env_compose_file "$root")"; [ -f "$env" ] || return 1
    case "$(lh_env_value "$env" LABHUB_MODE)" in 1) in_stack=true ;; 2) in_stack=false ;; *) return 1 ;; esac
  fi
  env_default_note "$root" "$env"
  command -v docker > /dev/null 2>&1 || lh_die "docker nicht gefunden"
  docker info > /dev/null 2>&1 || lh_die "Docker antwortet nicht. Läuft Docker, und darf dieser Benutzer es benutzen (sonst mit sudo starten)?"
  LH_STACK="$(lh_env_value "$env" LABHUB_STACK)"; LH_STACK="${LH_STACK:-labhub}"
  # shellcheck disable=SC2034 # liest backup.sh
  LH_OBJECT_STORE="$(lh_env_value "$env" OBJECT_STORE)"
  DB_NAME="$(lh_env_value "$env" DB_NAME)"; DB_NAME="${DB_NAME:-labhub}"
  DB_USER="$(lh_env_value "$env" DB_USER)"; DB_USER="${DB_USER:-labhub}"
  lh_info "Installation erkannt: Stack $LH_STACK ($env)"
  if [ "${in_stack:-true}" = true ]; then
    LH_PG_CONTAINER="$(lh_container db)"
    [ -n "$LH_PG_CONTAINER" ] || lh_die "Die Datenbank (Dienst ${LH_STACK}_db) läuft auf diesem Rechner nicht. Prüfen: docker service ps ${LH_STACK}_db (bei mehreren Knoten dort ausführen, wo sie läuft)."
  else
    DB_HOST="$(lh_env_value "$env" DB_HOST)"; DB_PORT="$(lh_env_value "$env" DB_PORT)"
    [ -n "$DB_HOST" ] || lh_die "DB_HOST fehlt in $env"
    local backend; backend="$(lh_container backend)"
    [ -n "$backend" ] || lh_die "Auf diesem Rechner läuft kein Replikat von ${LH_STACK}_backend (von dort liest das Skript das Datenbank-Passwort). Prüfen: docker service ps ${LH_STACK}_backend"
    # Über die Variable des Containers: im Bestand heißt die Secret-Datei anders als im neuen Aufbau.
    # shellcheck disable=SC2016
    DB_PASSWORD="$(docker exec "$backend" sh -c 'cat "$DB_PASSWORD_FILE"')" || lh_die "Datenbank-Passwort aus ${LH_STACK}_backend nicht lesbar"
    LH_PG_IMAGE=postgres:17
    if [ "$(lh_env_value "$env" DB_TLS)" = disable ]; then PGSSLMODE=disable; else PGSSLMODE=require; fi
    export PGSSLMODE
  fi
}

lh_db_init() {
  PG_HOST="${DB_HOST:-127.0.0.1}"; PG_PORT="${DB_PORT:-5432}"; PG_USER="${DB_USER:-labhub}"
  if [ -n "${DB_PASSWORD_FILE:-}" ]; then
    [ -r "$DB_PASSWORD_FILE" ] || lh_die "DB_PASSWORD_FILE nicht lesbar"
    PGPASSWORD="$(tr -d '\r\n' < "$DB_PASSWORD_FILE")"
  elif [ -n "${DB_PASSWORD:-}" ]; then
    PGPASSWORD="$DB_PASSWORD"
  else
    PGPASSWORD=""
  fi
  export PGPASSWORD
}

# lh_pg <werkzeug> <argumente...>: führt pg_dump, pg_restore oder psql mit Verbindungsangaben aus (stdin/stdout durchgereicht).
lh_pg() {
  local tool="$1"; shift
  if [ -n "${LH_PG_CONTAINER:-}" ]; then
    docker exec -i -e PGPASSWORD "$LH_PG_CONTAINER" "$tool" -U "$PG_USER" "$@"
  elif [ -n "${LH_PG_IMAGE:-}" ]; then
    docker run --rm -i --network host -e PGPASSWORD -e PGSSLMODE "$LH_PG_IMAGE" "$tool" -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" "$@"
  else
    command -v "$tool" > /dev/null 2>&1 || lh_die "$tool nicht gefunden (PostgreSQL-Client installieren oder LH_PG_CONTAINER setzen)"
    "$tool" -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" "$@"
  fi
}

# lh_sql <datenbank> <sql>: eine Abfrage, Ausgabe ohne Spaltenköpfe und Ausrichtung.
lh_sql() { lh_pg psql -X -A -t -v ON_ERROR_STOP=1 -d "$1" -c "$2"; }

# SHA-256 einer Datei (nur der Hex-Wert).
lh_hash() {
  if command -v sha256sum > /dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum > /dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1
  else lh_die "weder sha256sum noch shasum gefunden"; fi
}

# Datenbanknamen nur in einfacher Form zulassen (gehen in SQL-Bezeichner).
lh_check_ident() {
  case "$1" in
    "" | *[!A-Za-z0-9_]* ) lh_die "ungültiger Datenbankname (nur A-Z a-z 0-9 _ erlaubt)" ;;
  esac
}
