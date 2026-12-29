#!/usr/bin/env bash
# Card 2197CF55: a fresh installation from nothing but the branch `deploy`, the way docs/ANLEITUNG-SWARM-START.md describes it:
# files on S3, PostgreSQL pinned to a node that is not the manager, backup, restore into the running stack, and recovery on an
# empty swarm. Runs on the manager of the throw-away swarm that scripts/e2e-swarm-cluster.sh IMAGE pinned starts (repository
# in the working directory). Default stack name, port and image repository of setup.sh.
# Needs: TAG, DB_NODE, S3_ENDPOINT, S3_BUCKET, S3_REGION, S3_ACCESS_KEY, S3_SECRET_KEY; the Docker API of DB_NODE on port 2375.
# shellcheck disable=SC2015  # ok/fail always return 0
set -euo pipefail
D=/srv/lab-hub-deploy
BACKUPS=/srv/labhub-backups
SAVED=/srv/labhub-secrets
MANAGER="$(docker info --format '{{.Name}}')"
fails=0
say() { printf '[pinned] %s\n' "$*"; }
ok() { say "ok   $*"; }
fail() { say "FAIL $*" >&2; fails=$((fails + 1)); }
die() { say "ABORT: $*" >&2; exit 1; }
on_node() { docker -H "tcp://$DB_NODE:2375" "$@"; }
run() { local what="$1"; shift; if timeout 900 "$@" > /tmp/last.log 2>&1 < /dev/null; then ok "$what"; else fail "$what"; sed 's/^/     /' /tmp/last.log >&2; diag; fi; }
refused() { local what="$1" text="$2"; shift 2; if timeout 900 "$@" > /tmp/last.log 2>&1 < /dev/null; then fail "$what (accepted)"; elif grep -qF -- "$text" /tmp/last.log; then ok "$what"; else fail "$what (other reason)"; sed 's/^/     /' /tmp/last.log >&2; fi; }
diag() {
  docker service ls >&2 || true
  for s in db migrate backend worker backup; do
    docker service ps --no-trunc --format "     [$s] {{.Node}} {{.CurrentState}} {{.Error}}" "labhub_$s" >&2 2>/dev/null || true
    docker service logs --raw --tail 15 "labhub_$s" 2>&1 | sed "s/^/     [$s] /" >&2 || true
  done
}
db_ctr() { on_node ps -q --filter label=com.docker.swarm.service.name=labhub_db | sed -n 1p; }
sql() { on_node exec "$(db_ctr)" psql -U labhub -d labhub -XAtq -v ON_ERROR_STOP=1 -c "$1"; }
runs_on() { docker service ps "$1" --filter desired-state=running --format '{{.Node}}' | sort -u | tr '\n' ' '; }
ready() { for _ in $(seq 1 60); do curl -fsS -m 3 http://127.0.0.1:8080/ready > /dev/null 2>&1 && return 0; sleep 2; done; return 1; }
newest() { "$D/deploy/swarm/restore.sh" --list 2>/dev/null | sed -n 's/^  //p' | tail -n 1; }
backup_now() { # prints the name of a new checked backup
  local before; before="$(newest)"
  sql "UPDATE backup_status SET requested_at = now()"
  for _ in $(seq 1 40); do sleep 5; [ "$(newest)" = "$before" ] || { newest; return 0; }; done
  return 1
}
clone() { rm -rf "$D"; git clone -q --branch deploy --single-branch "file://$PWD" "$D"; }
write_answers() { # extra lines from stdin
  umask 077
  { printf '%s\n' "LABHUB_IMAGE_TAG=$TAG" PUBLIC_DOMAIN=localhost OBJECT_STORE=s3 "S3_ENDPOINT=$S3_ENDPOINT" "S3_BUCKET=$S3_BUCKET" \
      "S3_REGION=$S3_REGION" "S3_ACCESS_KEY=$S3_ACCESS_KEY" "S3_SECRET_KEY=$S3_SECRET_KEY" "DB_NODE=$DB_NODE" "BACKUP_TARGET=$BACKUPS"
    cat; } > /srv/answers
}
check_installed() {
  ready && ok "/ready 200" || fail "/ready"
  [ "$(runs_on labhub_db)" = "$DB_NODE " ] && ok "database on $DB_NODE" || fail "database on $(runs_on labhub_db)"
  [ "$(docker node ls --filter node.label=labhub-db=true --format '{{.Hostname}}')" = "$DB_NODE" ] && ok "exactly this node carries the label" || fail "label"
  [ "$(runs_on labhub_backup)" = "$DB_NODE " ] && ok "backup service on $DB_NODE" || fail "backup on $(runs_on labhub_backup)"
  docker exec "$(docker ps -q --filter label=com.docker.swarm.service.name=labhub_backend | sed -n 1p)" docker-entrypoint.sh storage-check > /tmp/storage.log 2>&1 || true
  # This line comes only after a real request to S3; with file storage the command says so instead.
  grep -qF 'storage-check: Objektspeicher ist in Ordnung.' /tmp/storage.log && ok "S3 answers" || fail "$(cat /tmp/storage.log)"
}
file_ok() { [ "$(on_node run --rm -v labhub_labhub-objects:/o:ro postgres:17 sh -c 'cat /o/smoke/older; stat -c %u /o/smoke/older' 2>&1 | tr '\n' ' ')" = "older file 10001 " ] && ok "older file is there and belongs to the application ($1)" || fail "older file ($1)"; }
marker_is() { [ "$(sql 'select v from smoke_marker')" = "$1" ] && ok "database has the state '$1' ($2)" || fail "database: $(sql 'select v from smoke_marker') instead of '$1' ($2)"; }

say "== Fresh installation from the branch deploy (S3, database on $DB_NODE, manager is $MANAGER)"
# The synchronisation makes a commit; a throwaway identity, as in the workflow that does it for real.
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.org GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.org
LH_DEPLOY_SRC=HEAD scripts/sync-deploy-branch.sh > /dev/null
clone
[ ! -e "$D/backend" ] && [ -f "$D/docs/ANLEITUNG-SWARM-START.md" ] && ok "clone has the scripts and the guide, no source code" || fail "content of the branch"
write_answers < /dev/null
run "setup.sh" "$D/deploy/swarm/setup.sh" --non-interactive --answers-file /srv/answers --save-generated "$SAVED"
[ "$fails" = 0 ] || die "installation failed"
check_installed
run "settings.sh --check" "$D/deploy/swarm/settings.sh" --check
refused "setup.sh does not move a running database" move-db.sh env SETUP_DB_NODE="$MANAGER" "$D/deploy/swarm/setup.sh" --non-interactive --no-deploy

say "== Backup"
on_node run --rm -v labhub_labhub-objects:/o postgres:17 sh -c 'mkdir -p /o/smoke && echo "older file" > /o/smoke/older && chown -R 10001:10001 /o/smoke'
sql "create table smoke_marker(v text); insert into smoke_marker values ('at backup time')" && ok "test data"
name="$(backup_now)" && ok "checked backup on request: $name" || { diag; die "no backup"; }

say "== Restore into the running stack"
sql "update smoke_marker set v = 'entered later'"
refused "unknown backup is refused" "keine vollständige Sicherung" "$D/deploy/swarm/restore.sh" 2001-01-01_000000 --yes
marker_is "entered later" "still running after the refusal"
on_node run --rm -v /srv:/s postgres:17 sh -c "cp -a /s/labhub-backups/$name /s/broken && printf x >> /s/broken/db.dump"
refused "damaged backup changes nothing" "Nicht zurückgespielt" "$D/deploy/swarm/restore.sh" /srv/broken --yes
ready && ok "/ready after the refused restore" || fail "/ready after the refused restore"
marker_is "entered later" "after the damaged backup"
run "restore.sh $name" "$D/deploy/swarm/restore.sh" "$name" --yes
marker_is "at backup time" "after the restore"
check_installed
[ "$(newest)" != "$name" ] && ok "the state before the restore was saved: $(newest)" || fail "no backup of the state before"
"$D/deploy/swarm/restore.sh" --list > /tmp/list.log 2>&1; grep -q "  $name" /tmp/list.log && ok "the restored backup is still in the list" || fail "restored backup was removed"

say "== Setting and update afterwards"
run "settings.sh --set" "$D/deploy/swarm/settings.sh" --set BACKUP_KEEP=5
run "update.sh --force" "$D/deploy/swarm/update.sh" --tag "$TAG" --force --yes
marker_is "at backup time" "after the update"

say "== Recovery on an empty swarm (server lost; backup, bucket and SECRET_KEY kept)"
docker stack rm labhub > /dev/null
for _ in $(seq 1 60); do [ -z "$(docker ps -q --filter label=com.docker.stack.namespace=labhub)$(on_node ps -aq --filter label=com.docker.stack.namespace=labhub)" ] && break; sleep 2; done
sleep 5
docker volume ls -q | grep '^labhub_' | xargs -r docker volume rm > /dev/null
on_node volume ls -q | grep '^labhub_' | xargs -r docker -H "tcp://$DB_NODE:2375" volume rm > /dev/null
docker secret ls --format '{{.Name}}' | grep '^labhub_' | xargs -r docker secret rm > /dev/null
docker node update --label-rm labhub-db "$DB_NODE" > /dev/null
[ -z "$(on_node volume ls -q | grep '^labhub_' || true)" ] && ok "volumes, secrets and label are gone" || fail "volumes left"
clone
echo "SECRET_KEY_FILE=$SAVED/labhub_secret_key" | write_answers
run "setup.sh with the kept SECRET_KEY" "$D/deploy/swarm/setup.sh" --non-interactive --answers-file /srv/answers
check_installed
run "restore.sh $name on the new installation" "$D/deploy/swarm/restore.sh" "$name" --yes
marker_is "at backup time" "after the recovery"
file_ok "after the recovery"
check_installed
c="$(docker ps -q --filter label=com.docker.swarm.service.name=labhub_backend | sed -n 1p)"
[ "$(docker exec "$c" sh -c 'cat "$SECRET_KEY_FILE"')" = "$(cat "$SAVED/labhub_secret_key")" ] && ok "same SECRET_KEY as before" || fail "SECRET_KEY differs"

[ "$fails" = 0 ] || { say "$fails failures"; exit 1; }
say "all green"
