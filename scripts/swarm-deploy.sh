#!/usr/bin/env bash
# Run from a manager. A Swarm config provides a cross-host deployment mutex.
# Übernommen von Todolino. Abweichungen: Namen; PostgreSQL im Stack (DB_IN_STACK, Entscheidung F2) mit Warten auf die
# Datenbank; zweiter Dienst worker; der alte Migrations-Job (replicated-job) eines Bestands wird einmal ersetzt;
# von Todolinos Feature-Overlays gibt es hier nur S3 (Push, Mail, GitHub, KI-Schlüssel nicht).
set -euo pipefail
cd "$(dirname "$0")/../deploy/swarm"
STACK=${STACK:-${LABHUB_STACK:-labhub}}
[[ "$STACK" =~ ^[a-z][a-z0-9-]*$ ]] || exit 2
# db.sh marks the env file while it switches the database (upgrade, move). Deploying now could start it on an empty volume.
if [[ -n "${DB_SWITCH:-}" ]]; then
  echo "Ein Upgrade oder Umzug der Datenbank wurde unterbrochen. Zurück auf den alten Stand: Label labhub-db auf $DB_SWITCH setzen (docker node update), Zeile DB_SWITCH aus .env löschen, dann update.sh --force (docs/DEPLOYMENT.md)." >&2
  exit 2
fi
# shellcheck source=../deploy/swarm/lock.sh
. ./lock.sh
lock=$(lock_name)
# deploy/swarm/update.sh takes the lock before it writes the tag and hands it over with LABHUB_DEPLOY_LOCK_TOKEN.
if [[ -n "${LABHUB_DEPLOY_LOCK_TOKEN:-}" ]]; then
  if ! lock_read || [[ "$LOCK_SEEN_TOKEN" != "$LABHUB_DEPLOY_LOCK_TOKEN" ]]; then
    echo "Deploy-Sperre $lock gehört nicht diesem Lauf (Übergabe von update.sh fehlgeschlagen); nichts geändert." >&2
    exit 2
  fi
elif ! lock_acquire swarm-deploy.sh "${LABHUB_IMAGE_TAG:-latest}"; then
  if lock_read; then lock_report >&2; else echo "Deploy-Sperre $lock konnte nicht angelegt werden: $LOCK_ERR" >&2; fi
  exit 1
fi
migration_running=0
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/${STACK}-deploy.XXXXXX")
placement_overlay="$work_dir/placement.yaml"
cleanup() {
  rm -rf "$work_dir"
  if [[ $migration_running == 1 ]]; then
    echo "Migration state uncertain; deployment lock retained: $lock. Inspect task before manually removing lock." >&2
  else
    docker config rm "$lock" >/dev/null
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
image=${BACKEND_IMAGE:-${LABHUB_IMAGE_REPO:-ghcr.io/magicalwig34653/lab-hub}:${LABHUB_IMAGE_TAG:-latest}}
# BACKEND_IMAGE (full reference) only overrides the migration image and must match an override file
# if the stack image is overridden too (the smoke test does this). Extra stack files (e.g. overrides) may be passed as space-separated STACK_EXTRA_FILES.
compose_args=(-c stack.yaml)
# shellcheck source=../deploy/swarm/placement.sh
. ./placement.sh
db_in_stack=${DB_IN_STACK:-true}
if [[ "$db_in_stack" == true ]]; then compose_args+=(-c stack.db.yaml); export DB_HOST=${DB_HOST:-db}; fi
# Datenbank-Version, Volume, Speichergrenze und die geplante Sicherung (Dienst backup, stack.backup.yaml).
# shellcheck source=../deploy/swarm/db.sh
. ./db.sh
db_defaults
if [[ "$db_in_stack" == true ]]; then db_memory || exit 2; fi
if [[ "$BACKUP_ENABLED" == true ]]; then compose_args+=(-c stack.backup.yaml); fi
# Optional placement (PLACEMENT_CONSTRAINTS, PLACEMENT_PREFERENCES, EXCLUDE_LABEL, PINNED_NODE ...): see placement.sh.
# Also exports BACKEND_PINNED_EFFECTIVE_REPLICAS / BACKEND_PINNED_CONSTRAINT for the backend-pinned service (stack.pinned.yaml).
rc=0; placement_prepare "$placement_overlay" || rc=$?
case $rc in 0) compose_args+=(-c "$placement_overlay") ;; 1) ;; *) exit 2 ;; esac
# backend-pinned exists in the stack only with PINNED_NODE. Without it an old empty service is removed after the deploy;
# one that still has replicas stops the deploy now, before anything has been changed.
if [[ -n "${PINNED_NODE:-}" ]]; then compose_args+=(-c stack.pinned.yaml); else placement_pinned_guard "$STACK" || exit 2; fi
pinned_replicas=$BACKEND_PINNED_EFFECTIVE_REPLICAS
# S3 credentials (stack.s3.yaml): only with OBJECT_STORE=s3, the S3 server itself is never part of the stack.
if [[ "${OBJECT_STORE:-db}" == s3 ]]; then
  placement_overlay_copy stack.s3.yaml "$work_dir/s3.yaml"
  compose_args+=(-c "$work_dir/s3.yaml")
fi
for f in ${STACK_EXTRA_FILES:-}; do compose_args+=(-c "$f"); done
# The one-shot migration below fails (without retry) if the DB is unreachable; a database in the stack is waited for.
# Required: DB_HOST and the external secrets (see .env.example).
# Fest (docs/ENV-INVENTUR.md): Werte aus der Umgebung zählen nicht.
replicas=2
workers=1
# True when the migrate service does not carry the database password secret named in the env file yet: after a rotation the
# migration would otherwise still log in with the old password, because the stack deploy only follows after it.
migrate_secrets_stale() {
  local carried name=${DB_PASSWORD_SECRET:-}
  [[ -n "$name" ]] || return 1
  carried=" $(docker service inspect --format '{{range .Spec.TaskTemplate.ContainerSpec.Secrets}}{{.SecretName}} {{end}}' "${STACK}_migrate" 2>/dev/null || true)"
  [[ "$carried" != *" $name "* ]]
}
# Die alten Skripte legten den Migrationsdienst als Job an; die Art eines Dienstes lässt sich nicht ändern.
if [[ -n "$(docker service inspect --format '{{if .Spec.Mode.ReplicatedJob}}job{{end}}' "${STACK}_migrate" 2>/dev/null || true)" ]]; then
  docker service rm "${STACK}_migrate" >/dev/null
fi
if ! docker service inspect "${STACK}_backend" >/dev/null 2>&1; then
  # Everything except the database starts only after the migration (final deploy below).
  # The first backup waits for the migrated database.
  BACKEND_REPLICAS=0 WORKER_REPLICAS=0 BACKEND_PINNED_EFFECTIVE_REPLICAS=0 BACKUP_REPLICAS=0 docker stack deploy --resolve-image never "${compose_args[@]}" "$STACK"
elif ! docker service inspect "${STACK}_migrate" >/dev/null 2>&1 || migrate_secrets_stale; then
  # Backend runs but the one-shot migrate service is missing (removed by hand, or replaced above) or still holds an old
  # secret (settings.sh --secret rotated it): recreate/update it without touching the running replica counts or image.
  current=$(docker service inspect --format '{{.Spec.Mode.Replicated.Replicas}}' "${STACK}_backend")
  current_worker=$(docker service inspect --format '{{.Spec.Mode.Replicated.Replicas}}' "${STACK}_worker" 2>/dev/null || echo 0)
  running_image=$(docker service inspect --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}' "${STACK}_backend")
  running_tag=${running_image%%@*}; running_tag=${running_tag##*:}
  # backend-pinned (only with PINNED_NODE) keeps its replica count as well.
  current_pinned=$(docker service inspect --format '{{.Spec.Mode.Replicated.Replicas}}' "${STACK}_backend-pinned" 2>/dev/null || echo 0)
  # Keep the backend on the image it runs now; it is updated only after the migration succeeded.
  LABHUB_IMAGE_TAG=$running_tag BACKEND_REPLICAS=$current WORKER_REPLICAS=$current_worker BACKEND_PINNED_EFFECTIVE_REPLICAS=$current_pinned docker stack deploy --resolve-image never "${compose_args[@]}" "$STACK"
fi
if [[ "$db_in_stack" == true ]]; then
  for ((i=0; i<90; i++)); do
    up=$(docker service ls --filter "name=${STACK}_db" --format '{{.Name}} {{.Replicas}}' | awk -v n="${STACK}_db" '$1==n {print $2}')
    updating=$(docker service inspect --format '{{if .UpdateStatus}}{{.UpdateStatus.State}}{{end}}' "${STACK}_db" 2>/dev/null || true)
    [[ "$up" == 1/1 && "$updating" != updating ]] && break
    sleep 2
  done
  [[ $i -lt 90 ]] || { echo "Datenbank ${STACK}_db läuft nach 3 Minuten nicht (Knoten-Label labhub-db=true gesetzt? docker service ps ${STACK}_db)." >&2; exit 1; }
fi
old_tasks=$(docker service ps --no-trunc --format '{{.ID}}' "${STACK}_migrate")
docker service scale "${STACK}_migrate=0" >/dev/null
migration_running=1
docker service update --detach --image "$image" --force --replicas 1 "${STACK}_migrate" >/dev/null
for ((i=0; i<120; i++)); do
  task=''
  while IFS= read -r candidate; do
    if ! grep -Fxq "$candidate" <<< "$old_tasks"; then task=$candidate; break; fi
  done < <(docker service ps --no-trunc --format '{{.ID}}' "${STACK}_migrate")
  if [[ -z "$task" ]]; then sleep 2; continue; fi
  state=$(docker inspect --format '{{.Status.State}}' "$task")
  case "$state" in
    complete) migration_running=0; break ;;
    failed|rejected) migration_running=0; echo "Migration failed: $task" >&2; exit 1 ;;
  esac
  sleep 2
done
[[ $i -lt 120 ]] || { echo 'Migration timeout' >&2; exit 1; }
# A backup target given as a path is created on the database node (the job needs the stack network, so only now).
if [[ "$BACKUP_ENABLED" == true ]]; then backup_target_ensure || echo "Sicherungsziel $BACKUP_TARGET auf dem Datenbank-Knoten nicht angelegt." >&2; fi
BACKEND_REPLICAS=$replicas WORKER_REPLICAS=$workers BACKEND_PINNED_EFFECTIVE_REPLICAS=$pinned_replicas docker stack deploy --resolve-image never "${compose_args[@]}" "$STACK"
# A changed limit or setting restarts the database; do not report success before it is up again.
if [[ "$db_in_stack" == true ]] && docker service inspect "${STACK}_db" >/dev/null 2>&1; then db_wait_settled "${STACK}_db" || exit 1; fi
# stack deploy does not prune: a switched-off backup service and the configs of older scripts are removed here.
if [[ "$BACKUP_ENABLED" != true ]]; then
  for s in backup backup-upload; do docker service rm "${STACK}_$s" >/dev/null 2>&1 || true; done
fi
for old_config in $(docker config ls --format '{{.Name}}' 2>/dev/null | grep "^${STACK}_bk_" | grep -v "^${BACKUP_CONFIG_PREFIX}_" || true); do
  docker config rm "$old_config" >/dev/null 2>&1 || true # still used by a task that is being replaced: next deploy
done
# PINNED_NODE removed: drop the now empty backend-pinned service (stack deploy does not prune).
placement_pinned_cleanup "$STACK" || exit 2
echo "Migration complete; rollout started for $replicas replicas${PINNED_NODE:+ (+ $pinned_replicas pinned on $PINNED_NODE)}. Check health before accepting rollout."
# Last, so that the warning is not lost above. The application is deployed either way; setup.sh and update.sh check again.
if [[ "$BACKUP_ENABLED" == true ]]; then backup_service_check || true; fi
