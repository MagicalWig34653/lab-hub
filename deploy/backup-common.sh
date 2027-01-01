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
    docker run --rm -i --network host -e PGPASSWORD "$LH_PG_IMAGE" "$tool" -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" "$@"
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

# ---- Free space. A disk that runs full stops the live database, so every way that writes a backup or restores one asks first.
# Exit code of the scripts when there is too little space.
# shellcheck disable=SC2034 # read by backup.sh, restore.sh and backup-service.sh
LH_NO_SPACE=28
# Stays free on every disk, on top of what the run needs.
LH_RESERVE_KB=$(( ${LH_SPACE_RESERVE_MB:-1024} * 1024 ))

# "device total available" in KB from the output of `df -Pk` (the fields around the percentage; mount points may hold spaces).
lh_df_fields() { awk '{ for (i = 4; i <= NF; i++) if ($i ~ /^([0-9]+%|-)$/) { r = $1 " " $(i - 3) " " $(i - 1); break } } END { if (r == "") exit 1; print r }'; }
# The same for the disk the database server keeps its data on, asked through the server: that works from any container or host.
# A disk that is full already counts as nothing free. Status 1: the server does not tell (external database without the right).
lh_df_db() {
  local out rc=0
  out="$(lh_pg psql -X -A -t -q -v ON_ERROR_STOP=1 -v VERBOSITY=sqlstate -d postgres \
    -c "CREATE TEMP TABLE lh_df (line text); COPY lh_df FROM PROGRAM 'df -Pk .' WITH (FORMAT csv, DELIMITER E'\\x01', QUOTE E'\\x02'); SELECT line FROM lh_df" 2>&1)" || rc=$?
  case "$out" in *53100*) echo "full 0 0"; return 0 ;; esac
  [ "$rc" = 0 ] || return 1
  lh_df_fields <<< "$out"
}
lh_du_kb() { { du -sk "$1" 2> /dev/null || true; } | awk '{ print $1 }'; }
# "size growth" of a database in KB: what its tables and indexes take, without the parts left out of a backup (csv as in
# backup.sh --without), and the journal a restore of it writes on top.
lh_db_kb() { # DATABASE WITHOUT
  local part skip=false out
  for part in $(printf '%s' "$2" | tr ',' ' '); do
    case "$part" in files) skip="$skip OR relname = 'object_chunks'" ;; invoice | dms) skip="$skip OR relname LIKE '${part}\\_%'" ;; esac
  done
  out="$(lh_sql "$1" "SELECT ceil(s / 1024) || ' ' || ceil(least(s, pg_size_bytes(current_setting('max_wal_size'))) / 1024) FROM (SELECT pg_database_size(current_database())
    - coalesce((SELECT sum(pg_total_relation_size(oid)) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r', 'm') AND ($skip)), 0) AS s) x")" || return 1
  [[ "$out" =~ ^[0-9]+\ [0-9]+$ ]] || return 1
  echo "$out"
}
# Upper bound in KB for the database a dump restores to. Files are bytea, twice their size in the dump text; other rows are
# short and get indexes on top, hence three times.
lh_dump_kb() { # FILE
  lh_pg pg_restore --data-only -f - < "$1" | LC_ALL=C awk '/^COPY public\.object_chunks /{ c = 1 } /^\\\.$/{ c = 0 } { if (c) a += length($0); else b += length($0) } END { printf "%.0f\n", (a * 0.6 + b * 3) / 1024 + 16384 }'
}
lh_size() { awk -v k="$1" 'BEGIN { if (k < 1048576) printf "%.0f MB", k / 1024; else printf "%.1f GB", k / 1048576 }' | tr . ,; }

# lh_space DIR DIR_KB DB_KB [DIR_MARGIN DB_MARGIN]: does DIR_KB fit into DIR and DB_KB onto the disk of the database, each plus
# the reserve? On one common disk both have to fit together. Empty DIR: nothing is written there; DB_KB 0: nothing there.
# Status 1 when not, with LH_FREE_KB, LH_NEED_KB and LH_PLACE (target, database, shared) of the disk that lacks most.
lh_space() {
  local t="" d="" need_t=$(( $2 + LH_RESERVE_KB + ${4:-0} )) need_d=$(( $3 + LH_RESERVE_KB + ${5:-0} )) free_t free_d
  LH_FREE_KB=0; LH_NEED_KB=0; LH_PLACE=""
  if [ -n "$1" ]; then t="$(df -Pk "$1" | lh_df_fields)" || lh_die "Freier Platz nicht messbar: $1"; fi
  if [ "$3" -gt 0 ]; then d="$(lh_df_db)" || { d=""; lh_info "Hinweis: Der freie Platz auf der Platte der Datenbank ist nicht messbar (externe Datenbank?)"; }; fi
  free_t="${t##* }"; free_d="${d##* }"
  # One disk: same device and size, or (file systems sharing a pool) exactly the same free space.
  if [ -n "$t" ] && [ -n "$d" ] && { [ "${t% *}" = "${d% *}" ] || [ "$free_t" = "$free_d" ]; }; then
    LH_FREE_KB="$free_d"; LH_NEED_KB=$(( need_t + need_d - LH_RESERVE_KB )); LH_PLACE=shared
  elif [ -n "$t" ] && { [ -z "$d" ] || [ $(( need_t - free_t )) -ge $(( need_d - free_d )) ]; }; then
    LH_FREE_KB="$free_t"; LH_NEED_KB="$need_t"; LH_PLACE=target
  elif [ -n "$d" ]; then
    LH_FREE_KB="$free_d"; LH_NEED_KB="$need_d"; LH_PLACE=database
  fi
  [ "$LH_FREE_KB" -ge "$LH_NEED_KB" ]
}
lh_no_space() {
  local where
  case "$LH_PLACE" in target) where="am Ziel" ;; database) where="auf der Platte der Datenbank" ;; *) where="auf der Platte von Ziel und Datenbank" ;; esac
  echo "FEHLER: Zu wenig Platz $where: $(lh_size "$LH_FREE_KB") frei, $(lh_size "$LH_NEED_KB") nötig, es fehlen $(lh_size $(( LH_NEED_KB - LH_FREE_KB ))). Nicht begonnen." >&2
}
# Nearest existing directory of a path that is still to be created.
lh_existing() { local d="$1"; while [ ! -d "$d" ]; do d="$(dirname "$d")"; done; echo "$d"; }
