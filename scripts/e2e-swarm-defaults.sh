#!/usr/bin/env bash
# Card 2197CF55: the four everyday cases with nothing but the default values of setup.sh (stack labhub, port 8080, published
# image, file storage in a volume, database on this node, production update monitor): fresh installation, one setting,
# update of an older installation, rollback. Runs on the manager of the throw-away swarm that
# scripts/e2e-swarm-cluster.sh IMAGE defaults starts (repository in the working directory) and needs GitHub and GHCR.
# Needs: TAG, the image under test under the default repository name.
# shellcheck disable=SC2015  # ok/fail always return 0
set -euo pipefail
D=/srv/lab-hub-deploy
URL=https://github.com/MagicalWig34653/lab-hub.git
# What an operator had on the day of the release: the branch `deploy` of that day and its image.
OLD_DEPLOY=8e08cea1db43 OLD_TAG=0.12.1
REPO="$PWD"
fails=0
say() { printf '[defaults] %s\n' "$*"; }
ok() { say "ok   $*"; }
fail() { say "FAIL $*" >&2; fails=$((fails + 1)); }
diag() {
  docker service ls >&2 || true
  for s in db migrate backend worker backup; do
    docker service ps --no-trunc --format "     [$s] {{.CurrentState}} {{.Error}}" "labhub_$s" >&2 2>/dev/null || true
    docker service logs --raw --tail 15 "labhub_$s" 2>&1 | sed "s/^/     [$s] /" >&2 || true
  done
}
# Prints the exact command, so the log is the record of what was typed.
run() {
  local start=$SECONDS
  if (cd "$D" && timeout 900 "$@") > /tmp/last.log 2>&1 < /dev/null; then ok "\$ $* ($((SECONDS - start)) s)"
  else fail "\$ $*"; sed 's/^/     /' /tmp/last.log >&2; diag; say "$fails failures"; exit 1; fi
}
sql() { docker exec "$(docker ps -q --filter label=com.docker.swarm.service.name=labhub_db | sed -n 1p)" psql -U labhub -d labhub -XAtq -v ON_ERROR_STOP=1 -c "$1"; }
image_tag() { local i; i="$(docker service inspect "labhub_$1" --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}')"; i="${i%%@*}"; printf '%s' "${i##*:}"; }
env_has() { local all; all="$(docker service inspect "labhub_$1" --format '{{range .Spec.TaskTemplate.ContainerSpec.Env}}{{println .}}{{end}}')"; grep -qx "$2" <<< "$all"; }
healthy() { # WHAT
  for _ in $(seq 1 60); do curl -fsS -m 3 http://127.0.0.1:8080/ready > /dev/null 2>&1 && { ok "$1: /ready 200, image $(image_tag backend), worker $(image_tag worker)"; return; }; sleep 2; done
  fail "$1: /ready"; diag
}
# Card 244456DD: /tmp is writable in every read-only service and the backup copy arrives on an SFTP server.
backup_copy() { run "$REPO/scripts/swarm-backup-copy-check.sh"; sed -n '/^\[backup-copy\]/s/^/     /p' /tmp/last.log; }
marker() { [ "$(sql 'select v from smoke_marker')" = kept ] && ok "data is there ($1)" || fail "data lost ($1)"; }

# The branch `deploy` as it will be after the merge: the published branch plus the content of this commit.
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.org GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.org
git fetch -q "$URL" deploy:deploy
LH_DEPLOY_SRC=HEAD scripts/sync-deploy-branch.sh

say "== 1. Fresh installation"
git clone -q --branch deploy --single-branch "file://$REPO" "$D"
run deploy/swarm/setup.sh --non-interactive
healthy "installed"
[ "$(docker node ls --filter node.label=labhub-db=true -q | wc -l | tr -d ' ')" = 1 ] && ok "one node carries the database label" || fail "label"
backup_copy

say "== 2. Change a setting"
run deploy/swarm/settings.sh --set DMS_OCR_ENABLED=false
run deploy/swarm/update.sh --force --yes
healthy "after the setting"
env_has backend DMS_OCR_ENABLED=false && ok "setting has arrived in the running service" || fail "setting has not arrived"

say "== 3. Update of an older installation"
docker stack rm labhub > /dev/null
for _ in $(seq 1 60); do [ -z "$(docker ps -aq --filter label=com.docker.stack.namespace=labhub)" ] && break; sleep 2; done
sleep 5
docker volume ls -q | grep '^labhub_' | xargs -r docker volume rm > /dev/null
docker secret ls --format '{{.Name}}' | grep '^labhub_' | xargs -r docker secret rm > /dev/null
rm -rf "$D"
git clone -q --branch deploy --single-branch "file://$REPO" "$D"
git -C "$D" reset -q --hard "$OLD_DEPLOY"
run deploy/swarm/setup.sh --non-interactive --tag "$OLD_TAG"
healthy "old installation"
sql "create table smoke_marker(v text); insert into smoke_marker values ('kept')"
run git pull --ff-only
run deploy/swarm/update.sh --yes
healthy "after the update to the published version"
[ "$(image_tag backend)" != "$OLD_TAG" ] && ok "newer image than $OLD_TAG" || fail "still $OLD_TAG"
marker "after the update"
published="$(image_tag backend)"
# The workaround an operator used for the missing /tmp must not get in the way of the next update.
run docker service update --detach=false --quiet --mount-add type=tmpfs,target=/tmp labhub_backup-upload
run deploy/swarm/update.sh --tag "$TAG" --yes
healthy "after the update to the image under test"
[ "$(image_tag backend)" = "$TAG" ] && ok "image under test is running" || fail "image $(image_tag backend)"
marker "after the second update"
backup_copy

say "== 4. Rollback"
run deploy/swarm/update.sh --rollback --yes
healthy "after the rollback"
[ "$(image_tag backend)$(image_tag worker)" = "$published$published-worker" ] && ok "back on $published" || fail "image $(image_tag backend)"
marker "after the rollback"
backup_copy
run deploy/swarm/settings.sh --check

[ "$fails" = 0 ] || { say "$fails failures"; exit 1; }
say "all green"
