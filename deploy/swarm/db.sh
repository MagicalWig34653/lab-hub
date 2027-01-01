#!/usr/bin/env bash
# The database in the stack without handwork: names and limits for the stack files, and the steps update.sh (major upgrade)
# and move-db.sh (other node) share. Source this file, do not execute it. Expects STACK and the variables of the env file.
# Both steps copy into a fresh instance (service `db-next`, new volume), compare every table row by row count and only then
# switch the service `db` over. The old volume stays untouched and is the way back.
DB_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# PostgreSQL major version of this state of the deploy scripts; update.sh upgrades an older installation to it.
# shellcheck disable=SC2034 # read by update.sh and setup.sh
PG_TARGET=17

db_say() { if declare -F say > /dev/null 2>&1; then say "$*"; else printf '%s\n' "$*"; fi; }
db_in_stack() { [ "${DB_IN_STACK:-true}" = true ]; }
# From 18 on the image keeps its data below /var/lib/postgresql (one directory per major version).
db_data_dir() { if [ "$1" -ge 18 ]; then echo /var/lib/postgresql; else echo /var/lib/postgresql/data; fi; }

# Variables stack.db.yaml and stack.backup.yaml interpolate.
db_defaults() {
  export PG_MAJOR="${PG_MAJOR:-17}"
  export DB_VOLUME="${DB_VOLUME:-${STACK}_labhub-db}"
  DB_DATA_DIR="$(db_data_dir "$PG_MAJOR")"; export DB_DATA_DIR
  if [ -z "${BACKUP_ENABLED:-}" ]; then if db_in_stack; then BACKUP_ENABLED=true; else BACKUP_ENABLED=false; fi; fi
  export BACKUP_ENABLED BACKUP_TARGET="${BACKUP_TARGET:-labhub-backups}"
  export BACKUP_KEEP="${BACKUP_KEEP:-14}" BACKUP_INTERVAL_HOURS="${BACKUP_INTERVAL_HOURS:-24}"
  if db_in_stack; then BACKUP_CONSTRAINT="node.labels.labhub-db == true"; else BACKUP_CONSTRAINT="node.role == manager"; fi
  if [ "${OBJECT_STORE:-db}" = fs ] || [ "${OBJECT_STORE:-db}" = s3 ]; then BACKUP_OBJECTS_PATH=/var/lib/lab-hub/objects; else BACKUP_OBJECTS_PATH=""; fi
  export BACKUP_CONSTRAINT BACKUP_OBJECTS_PATH
  # Swarm configs cannot change their content: a new version of the scripts gets new names.
  BACKUP_CONFIG_PREFIX="${STACK}_bk_$(backup_files | while read -r _ f; do cat "$DB_LIB_DIR/$f"; done | cksum | cut -d' ' -f1)"
  export BACKUP_CONFIG_PREFIX
}
# Config key and file (relative to deploy/swarm), same list as in stack.backup.yaml.
backup_files() {
  printf '%s\n' "service backup-service.sh" "backup ../backup.sh" "restore ../restore.sh" "common ../backup-common.sh" "secrets secrets.sh"
}
# Target inside the backup container, same list as in stack.backup.yaml.
backup_path() { case "$1" in service) echo /lh/backup-service.sh ;; backup) echo /lh/backup.sh ;; restore) echo /lh/restore.sh ;; common) echo /lh/backup-common.sh ;; secrets) echo /lh/swarm/secrets.sh ;; esac; }

# A volume of the stack or a host path as --mount argument.
db_mount() { # SOURCE TARGET
  case "$1" in /*) echo "type=bind,source=$1,target=$2" ;; *) echo "type=volume,source=${STACK}_$1,target=$2" ;; esac
}
# Node the running task of a service is on (empty: not running).
db_node_of() { docker service ps "$1" --filter desired-state=running --format '{{.Node}}' 2> /dev/null | sed -n 1p; }

# Waits until no task of the service runs any more (before its volume is used by something else).
db_wait_stopped() {
  local states i
  for ((i = 0; i < 90; i++)); do
    states="$(docker service ps "$1" --format '{{.CurrentState}}' 2> /dev/null || true)"
    case "$states" in *Running*|*Starting*|*Preparing*|*Ready*|*Assigned*|*Accepted*) sleep 2 ;; *) return 0 ;; esac
  done
  echo "Dienst $1 ließ sich nicht anhalten (docker service ps $1)." >&2; return 1
}
db_wait_up() {
  local r i
  for ((i = 0; i < 120; i++)); do
    r="$(docker service ls --filter "name=$1" --format '{{.Name}} {{.Replicas}}' | awk -v n="$1" '$1 == n {print $2}')"
    case "$r" in */*) [ "${r%%/*}" != "${r##*/}" ] || return 0 ;; esac
    sleep 2
  done
  echo "Dienst $1 läuft nicht (docker service ps $1)." >&2; return 1
}

# Waits until a rolling update of the service is through: a changed limit or version restarts the database, and whatever comes
# next (/ready, the size measurement, a backup) needs it up again.
db_wait_settled() {
  local i
  sleep 3
  for ((i = 0; i < 120; i++)); do
    [ "$(docker service inspect "$1" --format '{{with .UpdateStatus}}{{.State}}{{end}}' 2> /dev/null)" = updating ] || break
    sleep 2
  done
  db_wait_up "$1"
}

# One-shot job in the stack network with the database password: db_job NAME IMAGE SCRIPT [service create options...].
# The log goes to stdout; exit code 0 only if the script succeeded.
db_job() {
  local svc="${STACK}_$1" image="$2" script="$3" state="" i
  shift 3
  docker service rm "$svc" > /dev/null 2>&1 || true
  docker service create --detach --quiet --no-resolve-image --name "$svc" --restart-condition none --network "${STACK}_labhub" \
    --secret "source=${DB_PASSWORD_SECRET:-labhub_db_password},target=db_password" "$@" --entrypoint bash "$image" -c "$script" > /dev/null || return 1
  for ((i = 0; i < ${DB_JOB_TIMEOUT:-3600}; i += 2)); do
    state="$(docker service ps "$svc" --no-trunc --format '{{.CurrentState}}|{{.Error}}' | sed -n 1p)"
    case "$state" in Complete*|Failed*|Rejected*) break ;; esac
    sleep 2
  done
  docker service logs --raw "$svc" 2>&1 || true
  docker service rm "$svc" > /dev/null 2>&1 || true
  case "$state" in Complete*) return 0 ;; esac
  echo "Auftrag $svc nicht erfolgreich: ${state:-kein Ergebnis}" >&2
  return 1
}

# Size of the database in MB; empty (with the job output on stderr) when it cannot be read.
db_size_mb() {
  local out at="-h '${DB_HOST:-db}' -p '${DB_PORT:-5432}' -U '${DB_USER:-labhub}' -d '${DB_NAME:-labhub}'"
  out="$(db_job dbsize "postgres:${PG_MAJOR:-17}" "for i in \$(seq 1 60); do pg_isready -q $at && break; sleep 2; done
    PGPASSWORD=\$(cat /run/secrets/db_password) psql $at -XAtqc 'select pg_database_size(current_database()) / 1048576'" 2>&1)" || true
  grep -E '^[0-9]+$' <<< "$out" | tail -n 1 || printf '%s\n' "$out" >&2
}

# Sets DB_MEMORY, DB_SHARED_BUFFERS and DB_CACHE_SIZE. DB_MEMORY_LIMIT=auto (default) follows the size of the database:
# below 1 GB: 1G, below 4 GB: 2G, below 16 GB: 4G, else 8G; never more than half of the database node's memory.
db_memory() {
  local mb size="" node bytes wanted="${DB_MEMORY_LIMIT:-auto}"
  case "$wanted" in
    auto)
      mb=1024
      if docker service inspect "${STACK}_db" > /dev/null 2>&1 && [ -n "$(db_node_of "${STACK}_db")" ]; then
        size="$(db_size_mb)"
        if [ -n "$size" ]; then
          if [ "$size" -ge 16384 ]; then mb=8192; elif [ "$size" -ge 4096 ]; then mb=4096; elif [ "$size" -ge 1024 ]; then mb=2048; fi
          node="$(db_node_of "${STACK}_db")"
          bytes="$(docker node inspect "$node" --format '{{.Description.Resources.MemoryBytes}}' 2> /dev/null || true)"
          if [[ "$bytes" =~ ^[0-9]+$ ]] && [ $(( bytes / 2097152 )) -lt "$mb" ]; then mb=$(( bytes / 2097152 )); fi
          [ "$mb" -ge 1024 ] || mb=1024
        else
          # Not measured: keep what runs now instead of falling back to the smallest limit.
          db_say "Datenbank: Größe nicht messbar, die laufende Speichergrenze bleibt"
          bytes="$(docker service inspect "${STACK}_db" --format '{{with .Spec.TaskTemplate.Resources}}{{with .Limits}}{{.MemoryBytes}}{{end}}{{end}}' 2> /dev/null || true)"
          if [[ "$bytes" =~ ^[0-9]+$ ]] && [ "$bytes" -gt 0 ]; then mb=$(( bytes / 1048576 )); fi
        fi
      fi ;;
    *[Gg]) mb=$(( ${wanted%?} * 1024 )) ;;
    *[Mm]) mb=${wanted%?} ;;
    *) echo "DB_MEMORY_LIMIT: auto oder eine Größe wie 2G (nicht '$wanted')" >&2; return 1 ;;
  esac
  export DB_MEMORY="${mb}M" DB_SHARED_BUFFERS="$(( mb / 4 ))MB" DB_CACHE_SIZE="$(( mb * 3 / 4 ))MB"
  db_say "Datenbank: Speichergrenze ${DB_MEMORY}${size:+ (Bestand ${size} MB)}"
}

# A host path as BACKUP_TARGET has to exist on the database node, which need not be the node these scripts run on.
backup_target_ensure() {
  case "$BACKUP_TARGET" in /*) ;; *) return 0 ;; esac
  local out
  # shellcheck disable=SC2016 # expands in the job
  out="$(db_job backupdir "postgres:${PG_MAJOR}" 'if [ -d "/host$P" ]; then echo vorhanden; else mkdir -p "/host$P" && chmod 700 "/host$P" && echo angelegt; fi' \
    --constraint "$BACKUP_CONSTRAINT" --mount type=bind,source=/,target=/host --env "P=$BACKUP_TARGET" 2>&1)" || { printf '%s\n' "$out" >&2; return 1; }
  case "$out" in *angelegt*) db_say "Sicherungsziel $BACKUP_TARGET auf dem Datenbank-Knoten angelegt. Soll dort ein Netzlaufwerk liegen, muss es auf diesem Knoten eingehängt sein." ;; esac
}
backup_service_running() {
  [[ "$(docker service ps "${STACK}_backup" --filter desired-state=running --format '{{.CurrentState}}' 2> /dev/null)" == Running* ]]
}
# Newest result line in the log of the backup service (empty: none yet or not readable).
db_backup_last() { docker service logs --raw --tail 500 "${STACK}_backup" 2>&1 | grep -E 'Sicherung geprüft|FEHLER' | tail -n 1 || true; }
backup_service_warning() {
  local why
  why="$(docker service ps "${STACK}_backup" --no-trunc --format '{{.CurrentState}} {{.Error}}' 2> /dev/null | sed -n 1p)"
  printf '%s\n' "ACHTUNG: Die Sicherung läuft NICHT. Der Dienst ${STACK}_backup startet nicht${why:+: $why}" \
    "  Ziel ${BACKUP_TARGET} auf dem Datenbank-Knoten prüfen (Verzeichnis vorhanden, Netzlaufwerk eingehängt?), dann: deploy/swarm/update.sh --force"
}
# After a deploy the backup service must actually run; a missing target or a failing start would otherwise go unnoticed.
backup_service_check() {
  local i
  for ((i = 0; i < ${BACKUP_START_TIMEOUT:-120}; i += 3)); do
    sleep 3
    ! backup_service_running || return 0
  done
  backup_service_warning >&2
  return 1
}

# Creates the configs of the backup scripts if the stack does not have them yet.
backup_configs_ensure() {
  local key file
  while read -r key file; do
    docker config inspect "${BACKUP_CONFIG_PREFIX}_$key" > /dev/null 2>&1 \
      || docker config create "${BACKUP_CONFIG_PREFIX}_$key" "$DB_LIB_DIR/$file" > /dev/null || return 1
  done < <(backup_files)
}
# Fills DB_SCRIPT_ARGS: the backup scripts at their paths inside a job.
declare -a DB_SCRIPT_ARGS=()
db_script_args() {
  local key
  backup_configs_ensure || return 1
  DB_SCRIPT_ARGS=()
  while read -r key _; do DB_SCRIPT_ARGS+=(--config "source=${BACKUP_CONFIG_PREFIX}_$key,target=$(backup_path "$key")"); done < <(backup_files)
}
# A checked backup now (dump, files, test restore) into BACKUP_TARGET, the same code as the scheduled service. With
# `space` it only checks whether there is room for it.
db_backup_now() {
  local args=()
  db_script_args || return 1
  args=("${DB_SCRIPT_ARGS[@]}" --stop-grace-period 30s --mount "$(db_mount "$BACKUP_TARGET" /backups)" --constraint "$BACKUP_CONSTRAINT")
  [ "${1:-}" != space ] || args+=(--env BACKUP_SPACE_ONLY=1)
  if [ -n "$BACKUP_OBJECTS_PATH" ]; then
    args+=(--mount "$(db_mount "${OBJECT_STORE_SOURCE:-labhub-objects}" "$BACKUP_OBJECTS_PATH"),readonly" --env "OBJECT_STORE_FS_PATH=$BACKUP_OBJECTS_PATH")
  fi
  db_job dbbackup "postgres:${PG_MAJOR}" 'exec bash /lh/backup-service.sh' "${args[@]}" \
    --env DB_HOST="${DB_HOST:-db}" --env DB_PORT="${DB_PORT:-5432}" --env DB_NAME="${DB_NAME:-labhub}" --env DB_USER="${DB_USER:-labhub}" \
    --env DB_PASSWORD_FILE=/run/secrets/db_password \
    --env BACKUP_ONCE=1 --env BACKUP_INTERVAL_HOURS=0 --env BACKUP_KEEP="$BACKUP_KEEP"
}

# Runs in a job: does the database `db` fit a second time? Measured where it is to go: at db-next if that runs already, before
# that on the disk this job itself is on (Docker keeps containers and volumes on the same one).
db_space_script() {
  cat <<'SPACE'
set -euo pipefail
. /lh/backup-common.sh
DB_HOST=db; lh_db_init
for i in $(seq 1 60); do pg_isready -q -h db -U "$DB_USER" -d "$DB_NAME" && break; sleep 2; done
kb="$(lh_db_kb "$DB_NAME" "")"; kb=$(( ${kb% *} + ${kb#* } ))
if [ "$SPACE_AT" = db-next ]; then DB_HOST=db-next; lh_db_init; dir=""; else dir=/; fi
if [ -n "$dir" ]; then lh_space "$dir" "$kb" 0; else lh_space "" 0 "$kb"; fi || { lh_no_space; exit "$LH_NO_SPACE"; }
SPACE
}
db_space_check() { # IMAGE NODE AT(node|db-next)
  db_script_args || return 1
  db_job dbspace "$1" "$(db_space_script)" "${DB_SCRIPT_ARGS[@]}" --constraint "node.hostname == $2" --env SPACE_AT="$3" \
    --env DB_NAME="${DB_NAME:-labhub}" --env DB_USER="${DB_USER:-labhub}" --env DB_PASSWORD_FILE=/run/secrets/db_password
}

# Runs in a job: copy database `db` into the empty `db-next`, then compare every table by row count.
db_copy_script() {
  cat <<'COPY'
set -euo pipefail
export PGPASSWORD="$(tr -d '\r\n' < /run/secrets/db_password)"
q() { psql -h "$1" -U "$DB_USER" -d "$DB_NAME" -XAtq -v ON_ERROR_STOP=1 -c "$2"; }
for h in db db-next; do
  for i in $(seq 1 180); do pg_isready -q -h "$h" -U "$DB_USER" -d "$DB_NAME" && break; sleep 2; done
  pg_isready -q -h "$h" -U "$DB_USER" -d "$DB_NAME" || { echo "Datenbank $h antwortet nicht"; exit 1; }
done
tables="SELECT format('%I.%I', schemaname, tablename) FROM pg_tables WHERE schemaname NOT IN ('pg_catalog', 'information_schema') ORDER BY 1"
[ -z "$(q db-next "$tables")" ] || { echo "Das Ziel ist nicht leer"; exit 1; }
pg_dump -h db -U "$DB_USER" -d "$DB_NAME" -Fc --no-owner | pg_restore -h db-next -U "$DB_USER" -d "$DB_NAME" --no-owner --exit-on-error
counts() { local t list; list="$(q "$1" "$tables")"; while IFS= read -r t; do [ -z "$t" ] || echo "$t $(q "$1" "SELECT count(*) FROM $t")"; done <<< "$list"; }
old="$(counts db)"; new="$(counts db-next)"
[ -n "$old" ] && [ "$old" = "$new" ] || { echo "Abweichung zwischen alt und neu:"; diff <(echo "$old") <(echo "$new") || true; exit 1; }
echo "Kopie geprüft: $(wc -l <<< "$old") Tabellen, $(awk '{ s += $2 } END { print s }' <<< "$old") Zeilen"
COPY
}

# db_copy IMAGE VOLUME DATA_DIR NODE: fresh instance db-next on NODE, filled from db. Writers must be stopped.
db_copy() {
  local image="$1" volume="$2" dir="$3" node="$4" next="${STACK}_db-next" rc=0
  docker service rm "$next" > /dev/null 2>&1 || true
  docker service create --detach --quiet --no-resolve-image --name "$next" --network "name=${STACK}_labhub,alias=db-next" \
    --secret "source=${DB_PASSWORD_SECRET:-labhub_db_password},target=db_password" \
    --env POSTGRES_DB="${DB_NAME:-labhub}" --env POSTGRES_USER="${DB_USER:-labhub}" --env POSTGRES_PASSWORD_FILE=/run/secrets/db_password \
    --mount "type=volume,source=$volume,target=$dir" --constraint "node.hostname == $node" "$image" > /dev/null || return 1
  db_wait_up "$next" || rc=1
  if [ "$rc" = 0 ] && declare -F db_fill > /dev/null; then
    db_fill "$image" || rc=1 # restore.sh: filled from a backup instead of the running database
  elif [ "$rc" = 0 ]; then
    db_space_check "$image" "$node" db-next && db_job dbcopy "$image" "$(db_copy_script)" --env DB_NAME="${DB_NAME:-labhub}" --env DB_USER="${DB_USER:-labhub}" || rc=1
  fi
  # Stop before the volume is used by db: two servers on one volume would destroy it.
  docker service scale --detach "$next=0" > /dev/null || rc=1
  db_wait_stopped "$next" || return 1
  docker service rm "$next" > /dev/null || rc=1
  return "$rc"
}

# Stops everything that writes to the database; db_resume_writers starts it again with the same replica counts.
declare -a DB_WRITERS=()
db_stop_writers() {
  local s n
  DB_WRITERS=()
  for s in backend backend-pinned worker backup backup-upload; do
    n="$(docker service inspect --format '{{.Spec.Mode.Replicated.Replicas}}' "${STACK}_$s" 2> /dev/null || echo 0)"
    [ "${n:-0}" -gt 0 ] 2> /dev/null || continue
    DB_WRITERS+=("${STACK}_$s=$n")
    docker service scale --detach "${STACK}_$s=0" > /dev/null || return 1
  done
  for s in ${DB_WRITERS[@]+"${DB_WRITERS[@]}"}; do db_wait_stopped "${s%=*}" || return 1; done
}
db_resume_writers() {
  local s
  for s in ${DB_WRITERS[@]+"${DB_WRITERS[@]}"}; do docker service scale --detach "$s" > /dev/null || db_say "WARNUNG: $s ließ sich nicht starten"; done
  DB_WRITERS=()
}

# db_switch IMAGE VOLUME DATA_DIR OLD_DATA_DIR [command run while db is stopped...]
db_switch() {
  local image="$1" volume="$2" dir="$3" old="$4"
  shift 4
  docker service scale --detach "${STACK}_db=0" > /dev/null || return 1
  db_wait_stopped "${STACK}_db" || return 1
  [ $# = 0 ] || "$@" || return 1
  # --mount-add replaces a mount with the same target; --mount-rm would remove that new one as well and the database would
  # start on an empty, nameless volume. So remove the old mount only when its target differs.
  local drop=()
  [ "$old" = "$dir" ] || drop=(--mount-rm "$old")
  docker service update --detach --no-resolve-image --image "$image" ${drop[@]+"${drop[@]}"} \
    --mount-add "type=volume,source=$volume,target=$dir" --replicas 1 "${STACK}_db" > /dev/null || return 1
  case " $(docker service inspect "${STACK}_db" --format '{{range .Spec.TaskTemplate.ContainerSpec.Mounts}}{{.Source}} {{end}}') " in
    *" $volume "*) ;;
    *) echo "Dienst ${STACK}_db hat das Volume $volume nicht eingebunden." >&2; return 1 ;;
  esac
  db_wait_up "${STACK}_db"
}

# Writes KEY=VALUE into the env file (replacing an existing line). Fails when the file cannot be written.
db_env_set() { # FILE KEY VALUE
  local tmp rc=0
  [ -f "$1" ] && [ -w "$1" ] || { echo "$1 ist nicht schreibbar" >&2; return 1; }
  tmp="$(mktemp "$1.XXXXXX")" || return 1
  { awk -v k="$2" -v v="$3" 'BEGIN { done = 0 } index($0, k "=") == 1 { if (!done) print k "=" v; done = 1; next } { print } END { if (!done) print k "=" v }' "$1" > "$tmp" \
    && cat "$tmp" > "$1"; } || rc=1
  rm -f "$tmp"; return "$rc"
}
db_env_unset() { # FILE KEY
  local tmp rc=0
  tmp="$(mktemp "$1.XXXXXX")" || return 1
  { awk -v k="$2" 'index($0, k "=") != 1' "$1" > "$tmp" && cat "$tmp" > "$1"; } || rc=1
  rm -f "$tmp"; return "$rc"
}
# ---- Which node the database is pinned to: exactly one node carries the label labhub-db=true.
db_labelled_nodes() { docker node ls --filter node.label=labhub-db=true -q 2> /dev/null; }
# "id hostname state availability" of a node given by hostname or id; fails when it does not exist or the name is ambiguous.
db_node_info() { docker node inspect "$1" --format '{{.ID}} {{.Description.Hostname}} {{.Status.State}} {{.Spec.Availability}}' 2> /dev/null; }
db_node_ready() { local info; info="$(db_node_info "$1")" && [[ "$info" == *" ready active" ]]; }
# Name of a running service that depends on the label (this stack first), empty when the label is free to move.
db_label_user() {
  local names s
  names="$(docker service ls --format '{{.Name}}' 2> /dev/null || true)"
  if grep -qx "${STACK}_db" <<< "$names"; then echo "${STACK}_db"; return 0; fi
  for s in $(grep '_db$' <<< "$names" || true); do
    case "$(docker service inspect "$s" --format '{{.Spec.TaskTemplate.Placement.Constraints}}' 2> /dev/null || true)" in *node.labels.labhub-db*) echo "$s"; return 0 ;; esac
  done
}
db_pin() { # NODE_ID: the label on this node and on no other
  local id
  for id in $(db_labelled_nodes); do [ "$id" = "$1" ] || docker node update --label-rm labhub-db "$id" > /dev/null || return 1; done
  docker node update --label-add labhub-db=true "$1" > /dev/null
}
# Moves the node label the services db and backup are bound to. Works also when FROM does not carry it (any more).
db_label() { # FROM TO
  docker node update --label-rm labhub-db "$1" > /dev/null 2>&1 || true
  docker node update --label-add labhub-db=true "$2" > /dev/null
}

# Puts the old state back after a failure or an interruption (uses the locals of db_replace).
db_undo() {
  trap '' INT TERM HUP
  docker service rm "${STACK}_db-next" > /dev/null 2>&1 || true
  docker service rm "${STACK}_dbbackup" "${STACK}_dbspace" "${STACK}_dbcopy" "${STACK}_dbrestore" > /dev/null 2>&1 || true
  if [ "$switching" = 1 ]; then
    echo "Zurück auf den alten Stand." >&2
    if db_switch "postgres:$old_major" "$old_volume" "$old_dir" "$dir" ${on_rollback[@]+"${on_rollback[@]}"}; then
      db_env_set "$env_file" PG_MAJOR "$old_major"; db_env_set "$env_file" DB_VOLUME "$old_volume"
      db_env_unset "$env_file" DB_SWITCH
    else
      echo "Bitte prüfen: docker service ps ${STACK}_db. Die Marke DB_SWITCH in $env_file sperrt weitere Deploys." >&2
    fi
  fi
  db_resume_writers
}

# db_replace ENV_FILE MAJOR TARGET_NODE: backup, copy, switch. Used for upgrade and move (empty node: stays where it is), and
# by restore.sh, which defines db_fill IMAGE (fills db-next from a backup) and db_fill_space (is there room for it), sets DB_KEEP_STOPPED=1 (the application starts
# only after the migration) and, on request, DB_SKIP_BACKUP=1.
# The caller may define db_on_switch and db_on_rollback; they run while db is stopped (move-db.sh moves the node label).
# Leaves the old volume in place and prints the way back; on failure, Ctrl-C or a lost connection the old state runs again.
# While it switches, the env file carries DB_SWITCH=<old node>: after a kill or power loss, deploys refuse until it is resolved.
db_replace() {
  local env_file="$1" major="$2" node="$3" old_major old_volume old_dir volume dir current switching=0
  local on_switch=() on_rollback=()
  if declare -F db_on_switch > /dev/null; then on_switch=(db_on_switch); on_rollback=(db_on_rollback); fi
  db_in_stack || { echo "Die Datenbank läuft nicht im Stack (DB_IN_STACK=false); Upgrade und Umzug macht ihr Betreiber." >&2; return 1; }
  db_defaults
  old_major="$PG_MAJOR"; old_volume="$DB_VOLUME"; old_dir="$DB_DATA_DIR"
  current="$(db_node_of "${STACK}_db")"
  [ -n "$current" ] || { echo "Die Datenbank (${STACK}_db) läuft nicht; erst beheben: docker service ps ${STACK}_db" >&2; return 1; }
  [ -f "$env_file" ] && [ -w "$env_file" ] && [ -w "$(dirname "$env_file")" ] || { echo "$env_file ist nicht schreibbar; nichts geändert." >&2; return 1; }
  node="${node:-$current}"
  volume="${STACK}_labhub-db-pg${major}-$(date -u +%Y%m%d%H%M%S)"
  dir="$(db_data_dir "$major")"
  # Room for the backup, its test restore and the copy, while everything still runs. After the backup the copy is measured again.
  db_say "Freien Platz prüfen"
  if { [ "${DB_SKIP_BACKUP:-0}" != 1 ] && ! db_backup_now space; } \
     || { [ "$node" != "$current" ] && ! db_space_check "postgres:$old_major" "$node" node; } \
     || { declare -F db_fill_space > /dev/null && ! db_fill_space; }; then
    echo "Nicht begonnen; lab-hub läuft unverändert weiter." >&2; return 1
  fi
  trap 'db_undo; exit 130' INT TERM HUP
  db_say "Anwendung anhalten (bis die Datenbank umgeschaltet ist, ist lab-hub nicht erreichbar)"
  db_stop_writers || { db_undo; trap - INT TERM HUP; return 1; }
  if [ "${DB_SKIP_BACKUP:-0}" = 1 ]; then db_say "Keine Sicherung vorher (--skip-backup)"
  else db_say "Vorher sichern (Dump, Dateien, Test-Restore) nach $BACKUP_TARGET"; fi
  if [ "${DB_SKIP_BACKUP:-0}" != 1 ] && ! db_backup_now; then db_undo; trap - INT TERM HUP; echo "Sicherung fehlgeschlagen; nichts geändert." >&2; return 1; fi
  db_say "Kopie in postgres:$major auf Knoten $node (Volume $volume)"
  if ! db_copy "postgres:$major" "$volume" "$dir" "$node"; then
    db_undo; trap - INT TERM HUP; echo "Kopie fehlgeschlagen; die Datenbank läuft unverändert weiter." >&2; return 1
  fi
  db_say "Umschalten"
  if ! db_env_set "$env_file" DB_SWITCH "$current"; then db_undo; trap - INT TERM HUP; return 1; fi
  switching=1
  if ! db_switch "postgres:$major" "$volume" "$dir" "$old_dir" ${on_switch[@]+"${on_switch[@]}"} \
     || ! db_env_set "$env_file" PG_MAJOR "$major" || ! db_env_set "$env_file" DB_VOLUME "$volume"; then
    echo "Umschalten fehlgeschlagen." >&2
    db_undo; trap - INT TERM HUP; return 1
  fi
  switching=0
  db_env_unset "$env_file" DB_SWITCH || db_say "WARNUNG: Zeile DB_SWITCH aus $env_file entfernen"
  export PG_MAJOR="$major" DB_VOLUME="$volume" DB_DATA_DIR="$dir"
  # pg_dump must not be older than the server, also if the deploy after an upgrade fails.
  if docker service inspect "${STACK}_backup" > /dev/null 2>&1; then
    docker service update --detach --no-resolve-image --image "postgres:$major" "${STACK}_backup" > /dev/null || db_say "WARNUNG: ${STACK}_backup läuft noch mit postgres:$old_major"
  fi
  [ "${DB_KEEP_STOPPED:-0}" = 1 ] || db_resume_writers
  trap - INT TERM HUP
  db_say "Datenbank umgeschaltet. Das alte Volume $old_volume bleibt auf Knoten $current als Rückweg liegen."
  db_say "Aufräumen, wenn alles geprüft ist (auf $current): docker volume rm $old_volume"
}
